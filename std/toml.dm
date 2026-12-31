// TOML 1.0 documents, read into Json values. Dates become text.
import { Json, writeJsonText } from "./json.dm";
import { Set } from "./set.dm";

const MAX_DEPTH: usize = 128;

export struct TomlError implements Display {
    message: String;
    line: u32;

    function format(self: &TomlError, out: &mut String): void {
        out.push(`line ${self.line}: ${self.message}`);
    }
}

export function parse(text: str): Result<Json, TomlError> {
    // Editors on Windows can mark a file as UTF-8 with a byte order mark.
    const mark: usize = text.startsWith("\u{FEFF}") ? 3 : 0;
    let parser = Parser { text: text, at: mark, closed: Set.new(), prefix: String.new(), depth: 0 };
    let root = Json.object();
    match (parser.document(&mut root)) {
        Ok(_) => { return Ok(root); },
        Err(message) => {
            let line: u32 = 1;
            for (const byte of text.bytes()[..parser.at.min(text.length)]) { if (*byte == '\n') { line += 1; } }
            return Err(TomlError { message: message, line: line });
        },
    }
}

type Step<T> = Result<T, String>;

function fail<T>(message: str): Step<T> {
    return Err(String.from(message));
}

// Find or create the table that a dotted path leads to. Paths continue into
// the last element of an array of tables.
function descend(root: &mut Json, path: []String): Step<&mut Json> {
    let table = root;
    for (const key of path) {
        match (table) {
            Object(fields) => {
                if (!fields.has(key)) { fields.set(key.clone(), Json.object()); }
                const next = fields.getMut(key)!;
                table = match (next) {
                    Array(items) => {
                        if (items.isEmpty()) { return Err(`'${key}' is not a table`); }
                        const last = items.length - 1;
                        items.atMut(last)
                    },
                    _ => next,
                };
            },
            _ => { return Err(`'${key}' extends a value that is not a table`); },
        }
    }
    return match (table) {
        Object(_) => Ok(table),
        _ => fail("a value is not a table"),
    };
}

struct Parser {
    text: str;
    at: usize;
    // Tables that cannot be defined or extended again.
    closed: Set<String>;
    prefix: String;
    depth: u32;

    function peek(self: &Parser): u8 {
        return self.at < self.text.length ? self.text[self.at] : 0;
    }

    function take(self: &mut Parser, byte: u8): bool {
        if (self.at >= self.text.length || self.text[self.at] != byte) { return false; }
        self.at += 1;
        return true;
    }

    function has(self: &Parser, word: str): bool {
        return self.text.bytes()[self.at..].length >= word.length
            && self.text.bytes()[self.at..self.at + word.length] == word.bytes();
    }

    function blanks(self: &mut Parser): void {
        while (self.peek() == ' ' || self.peek() == '\t') { self.at += 1; }
    }

    // Skip a comment and the end of the line.
    function lineEnd(self: &mut Parser): Step<void> {
        self.blanks();
        if (self.peek() == '#') { while (self.at < self.text.length && self.peek() != '\n') { self.at += 1; } }
        self.take('\r');
        if (self.at < self.text.length && !self.take('\n')) { return fail("expected the end of the line"); }
        return Ok();
    }

    // Skip space, comments, and line breaks.
    function gap(self: &mut Parser): Step<void> {
        while (true) {
            self.blanks();
            const byte = self.peek();
            if (byte != '#' && byte != '\n' && byte != '\r') { return Ok(); }
            self.lineEnd()?;
        }
        return Ok();
    }

    function document(self: &mut Parser, root: &mut Json): Step<void> {
        let path = Vector<String>.new();
        while (true) {
            self.gap()?;
            if (self.at == self.text.length) { return Ok(); }
            if (!self.take('[')) {
                const table = descend(root, &path)?;
                self.entry(table)?;
                self.lineEnd()?;
                continue;
            }
            const many = self.take('[');
            self.blanks();
            path = self.keyPath()?;
            if (!self.take(']') || many && !self.take(']')) { return fail("expected ']'"); }
            self.lineEnd()?;
            const name = path.join("\0");
            if (many) {
                const last = path.pop()!;
                const table = descend(root, &path)?;
                if (self.closed.has(&name)) { return Err(`table '${last}' is already defined`); }
                self.append(table, &last)?;
                self.reopen(&name);
                path.push(last);
            } else {
                if (!self.closed.add(name.clone())) { return Err(`table '${path.join(".")}' is already defined`); }
                descend(root, &path)?;
            }
            self.prefix = name;
        }
        return Ok();
    }

    // A new array element starts with none of its tables defined.
    private function reopen(self: &mut Parser, name: str): void {
        const inner = `${name}\0`;
        let kept = Set<String>.new();
        for (const item of self.closed.iterate()) { if (!item.startsWith(&inner)) { kept.add(item.clone()); } }
        self.closed = kept;
    }

    private function append(self: &mut Parser, table: &mut Json, key: str): Step<void> {
        match (table) {
            Object(fields) => {
                if (!fields.has(key)) { fields.set(String.from(key), Json.array()); }
                match (fields.getMut(key)!) {
                    Array(items) => { items.push(Json.object()); },
                    _ => { return Err(`'${key}' is not an array of tables`); },
                }
            },
            _ => { return fail("a value is not a table"); },
        }
        return Ok();
    }

    // key = value
    function entry(self: &mut Parser, table: &mut Json): Step<void> {
        let path = self.keyPath()?;
        if (!self.take('=')) { return fail("expected '='"); }
        self.blanks();
        const value = self.value()?;
        const key = path.pop()!;
        if (!path.isEmpty() && self.closed.has(&`${self.prefix}\0${path.join("\0")}`)) {
            return Err(`table '${path.join(".")}' is already defined`);
        }
        match (descend(table, &path)?) {
            Object(fields) => {
                if (fields.has(&key)) { return Err(`key '${key}' is already defined`); }
                fields.set(key, value);
            },
            _ => {},
        }
        return Ok();
    }

    function keyPath(self: &mut Parser): Step<Vector<String>> {
        let path = Vector<String>.new();
        while (true) {
            // Every key is a table inside of the last one.
            if (path.length == MAX_DEPTH) { return fail("the document is nested too deeply"); }
            self.blanks();
            path.push(self.key()?);
            self.blanks();
            if (!self.take('.')) { return Ok(path); }
        }
        return Ok(path);
    }

    function key(self: &mut Parser): Step<String> {
        if (self.peek() == '"' || self.peek() == '\'') { return self.string(false); }
        const start = self.at;
        while (true) {
            const byte = self.peek();
            const letter = byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte == '_' || byte == '-';
            if (!letter && !(byte >= '0' && byte <= '9')) { break; }
            self.at += 1;
        }
        if (start == self.at) { return fail("expected a key"); }
        return Ok(String.from(self.text[start..self.at]));
    }

    function value(self: &mut Parser): Step<Json> {
        self.depth += 1;
        if (self.depth > MAX_DEPTH as u32) { return fail("the document is nested too deeply"); }
        const result = match (self.peek()) {
            '"' | '\'' => self.string(true).map((text) => Json.Text(text)),
            '[' => self.array(),
            '{' => self.inlineTable(),
            _ => self.scalar(),
        };
        self.depth -= 1;
        return result;
    }

    function array(self: &mut Parser): Step<Json> {
        self.at += 1;
        let items = Vector<Json>.new();
        while (true) {
            self.gap()?;
            if (self.take(']')) { return Ok(Json.Array(items)); }
            items.push(self.value()?);
            self.gap()?;
            if (!self.take(',') && self.peek() != ']') { return fail("expected ',' or ']'"); }
        }
        return fail("unterminated array");
    }

    function inlineTable(self: &mut Parser): Step<Json> {
        self.at += 1;
        let table = Json.object();
        self.blanks();
        if (self.take('}')) { return Ok(table); }
        while (true) {
            self.blanks();
            self.entry(&mut table)?;
            self.blanks();
            if (self.take('}')) { return Ok(table); }
            if (!self.take(',')) { return fail("expected ',' or '}'"); }
        }
        return Ok(table);
    }

    // Booleans, numbers, and dates.
    function scalar(self: &mut Parser): Step<Json> {
        const start = self.at;
        while (true) {
            const byte = self.peek();
            const used = byte >= '0' && byte <= '9' || byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z'
                || byte == '+' || byte == '-' || byte == '.' || byte == '_' || byte == ':'
                || byte == ' ' && self.at == start + 10 && self.text[start + 4] == '-' && self.at + 1 < self.text.length
                && self.text[self.at + 1] >= '0' && self.text[self.at + 1] <= '9';
            if (!used) { break; }
            self.at += 1;
        }
        const text = self.text[start..self.at];
        if (text == "true") { return Ok(Json.Bool(true)); }
        if (text == "false") { return Ok(Json.Bool(false)); }
        if (text.length >= 8 && (text[2] == ':' || text.length >= 10 && text[4] == '-' && text[7] == '-')) {
            return Ok(Json.from(text));
        }
        const number = parseNumber(text);
        if (number == null) { return Err(text.length == 0 ? String.from("expected a value") : `invalid value '${text}'`); }
        return Ok(number!);
    }

    // Basic strings process escapes and literal strings do not. Three quotes
    // start a string that can span lines.
    function string(self: &mut Parser, multiline: bool): Step<String> {
        const quote = self.peek();
        const basic = quote == '"';
        const triple = basic ? "\"\"\"" : "'''";
        const long = multiline && self.has(triple);
        self.at += long ? 3 : 1;
        if (long) {
            self.take('\r');
            self.take('\n');
        }
        let out = String.new();
        while (true) {
            if (self.at >= self.text.length) { return fail("unterminated string"); }
            const byte = self.peek();
            if (byte == quote && (!long || self.has(triple))) {
                self.at += long ? 3 : 1;
                // Up to two quotes can precede the closing ones.
                for (const _ of 0..2) { if (long && self.take(quote)) { out.pushAscii(quote); } }
                return Ok(out);
            }
            if (byte == '\n' && !long) { return fail("unterminated string"); }
            if (byte < 32 && byte != '\t' && byte != '\n' && byte != '\r') { return fail("control characters must be escaped"); }
            if (basic && byte == '\\') {
                self.at += 1;
                self.escape(long, &mut out)?;
                continue;
            }
            const start = self.at;
            self.at += 1;
            while (self.at < self.text.length && self.peek() >= 128 && (self.peek() & 0xC0) == 0x80) { self.at += 1; }
            out.push(self.text[start..self.at]);
        }
        return fail("unterminated string");
    }

    private function escape(self: &mut Parser, long: bool, out: &mut String): Step<void> {
        const byte = self.peek();
        self.at += 1;
        match (byte) {
            'b' => { out.pushAscii(8); },
            't' => { out.push("\t"); },
            'n' => { out.push("\n"); },
            'f' => { out.pushAscii(12); },
            'r' => { out.push("\r"); },
            '"' => { out.push("\""); },
            '\\' => { out.push("\\"); },
            'u' | 'U' => {
                const count: usize = byte == 'u' ? 4 : 8;
                if (self.at + count > self.text.length) { return fail("malformed escape"); }
                let digits = String.new();
                for (const _ of 0..count) {
                    if (self.peek() >= 128) { return fail("malformed escape"); }
                    digits.pushAscii(self.peek());
                    self.at += 1;
                }
                const scalar = digits.parseU64Base(16) ?? 0x110000;
                if (scalar > 0x10FFFF || scalar >= 0xD800 && scalar < 0xE000) { return fail("malformed escape"); }
                out.pushChar(scalar as u32);
            },
            _ => {
                // A backslash at the end of a line skips following space.
                self.at -= 1;
                self.blanks();
                if (!long || self.peek() != '\n' && self.peek() != '\r') { return fail("unknown escape"); }
                while (self.peek() == ' ' || self.peek() == '\t' || self.peek() == '\n' || self.peek() == '\r') { self.at += 1; }
            },
        }
        return Ok();
    }
}

function parseNumber(text: str): Json | null {
    const negative = text.startsWith("-");
    const body = negative || text.startsWith("+") ? text[1..] : text;
    if (body == "inf") { return Json.Number(negative ? -1.0 / 0.0 : 1.0 / 0.0); }
    if (body == "nan") { return Json.Number(0.0 / 0.0); }
    // Underscores separate digits.
    for (const i of 0..body.length) {
        if (body[i] != '_') { continue; }
        if (i == 0 || i + 1 == body.length || body[i - 1] == '_') { return null; }
    }
    const digits = body.replace("_", "");
    if (digits.length == 0 || digits[0] < '0' || digits[0] > '9') { return null; }
    for (const (prefix, base) of [("0x", 16 as u32), ("0o", 8), ("0b", 2)]) {
        const rest = digits.stripPrefix(*prefix);
        if (rest == null) { continue; }
        const value = rest!.parseU64Base(*base);
        if (value == null || value! > 9223372036854775807 || body.length != text.length) { return null; }
        return Json.Int(value! as i64);
    }
    if (digits.length > 1 && digits[0] == '0' && digits[1] != '.' && digits[1] != 'e' && digits[1] != 'E') { return null; }
    const signed = negative ? `-${digits}` : digits.clone();
    const whole = signed.parseI64();
    if (whole != null) { return Json.Int(whole!); }
    if (!digits.contains(".") && !digits.contains("e") && !digits.contains("E")) { return null; }
    const point = digits.indexOf(".");
    if (point != null && (point! + 1 == digits.length || digits[point! + 1] < '0' || digits[point! + 1] > '9')) { return null; }
    const value = signed.parseF64();
    return value == null ? null : Some(Json.Number(value!));
}

// Append a key, quoted when needed.
export function writeKey(key: str, out: &mut String): void {
    let bare = key.length > 0;
    for (const byte of key.bytes()) {
        const letter = *byte >= 'a' && *byte <= 'z' || *byte >= 'A' && *byte <= 'Z' || *byte == '_' || *byte == '-';
        if (!letter && !(*byte >= '0' && *byte <= '9')) { bare = false; }
    }
    if (bare) { out.push(key); } else { writeJsonText(key, out); }
}
