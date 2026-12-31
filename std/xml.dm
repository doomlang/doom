// Reads and writes XML, such as feeds, SVG images, and the files inside of
// office documents.
//
//     const feed = parseXml(text)?;
//     for (const item of feed.find("channel")!.all("item")) { println(item.textOf("title") ?? "no title"); }
//
// Entities that a document defines itself are errors, because they can make
// small documents huge or lead to other files.
// Deeper documents are errors.
const DEPTH_LIMIT: usize = 512;

// What went wrong, and where.
export struct XmlError implements Clone, Display {
    message: String;
    line: usize;
    column: usize;

    function format(self: &XmlError, out: &mut String): void {
        out.push(`line ${self.line}, column ${self.column}: ${self.message}`);
    }
}

export enum XmlNode implements Clone, Equal {
    Element(element: XmlElement),
    // Without the marks for special characters: "a < b".
    Text(text: String),
}

export struct XmlElement implements Clone, Display, Equal {
    // With its prefix, as in "svg:path".
    name: String;
    // Names and values in the order of the document.
    attributes: Vector<(String, String)>;
    children: Vector<XmlNode>;

    function new(name: str): XmlElement {
        return XmlElement { name: name.toString(), attributes: Vector.new(), children: Vector.new() };
    }

    // An element with nothing but text in it.
    function withText(name: str, text: str): XmlElement {
        let element = XmlElement.new(name);
        element.addText(text);
        return element;
    }

    function attribute(self: &XmlElement, name: str): str | null {
        for (const (key, value) of &self.attributes) { if (*key == name) { return Some(value.asStr()); } }
        return null;
    }

    // Add an attribute, or change the one with this name.
    function setAttribute(self: &mut XmlElement, name: str, value: str): void {
        for (const item of &mut self.attributes) {
            if (item.0 != name) { continue; }
            item.1 = value.toString();
            return;
        }
        self.attributes.push((name.toString(), value.toString()));
    }

    function add(self: &mut XmlElement, child: XmlElement): void {
        self.children.push(XmlNode.Element(child));
    }

    function addText(self: &mut XmlElement, text: str): void {
        self.children.push(XmlNode.Text(text.toString()));
    }

    // The elements directly inside of this one.
    function elements(self: &XmlElement): Vector<&XmlElement> {
        let out = Vector<&XmlElement>.new();
        for (const child of &self.children) { match (child) { Element(element) => { out.push(element); }, Text(_) => {} } }
        return out;
    }

    // The first element with a name directly inside of this one.
    function find(self: &XmlElement, name: str): &XmlElement | null {
        for (const child of &self.children) {
            match (child) { Element(element) => { if (element.name == name) { return Some(element); } }, Text(_) => {} }
        }
        return null;
    }

    // All elements with a name directly inside of this one.
    function all(self: &XmlElement, name: str): Vector<&XmlElement> {
        let out = Vector<&XmlElement>.new();
        for (const child of &self.children) {
            match (child) { Element(element) => { if (element.name == name) { out.push(element); } }, Text(_) => {} }
        }
        return out;
    }

    // All text inside of this element and those in it.
    function text(self: &XmlElement): String {
        let out = String.new();
        self.collect(&mut out);
        return out;
    }

    // The text of the first element with a name.
    function textOf(self: &XmlElement, name: str): String | null {
        const found = self.find(name);
        return found == null ? null : Some(found!.text());
    }

    private function collect(self: &XmlElement, out: &mut String): void {
        for (const child of &self.children) { match (child) { Element(element) => { element.collect(out); }, Text(text) => { out.push(text); } } }
    }

    // The element as XML, without any added space.
    function format(self: &XmlElement, out: &mut String): void {
        self.write(out, null);
    }

    // The element with a line for each one that has no text next to it.
    function toPrettyString(self: &XmlElement): String {
        let out = String.new();
        self.write(&mut out, Some(0));
        out.push("\n");
        return out;
    }

    // A whole document, which begins with the version of XML.
    function toDocument(self: &XmlElement): String {
        return `<?xml version="1.0" encoding="UTF-8"?>\n${self.toPrettyString()}`;
    }

    private function write(self: &XmlElement, out: &mut String, indent: usize | null): void {
        out.push(`<${self.name}`);
        for (const (name, value) of &self.attributes) {
            out.push(` ${name}="`);
            escapeInto(value, true, out);
            out.push("\"");
        }
        if (self.children.isEmpty()) {
            out.push("/>");
            return;
        }
        out.push(">");
        // Space next to text would change the text.
        const hasText = self.children.iterate().some((child) => match (*child) { Text(_) => true, Element(_) => false });
        const inner = hasText || indent == null ? null : Some(indent! + 1);
        for (const child of &self.children) {
            if (inner != null) { out.push(`\n${"  ".repeat(inner!)}`); }
            match (child) { Element(element) => { element.write(out, inner); }, Text(text) => { escapeInto(text, false, out); } }
        }
        if (inner != null) { out.push(`\n${"  ".repeat(inner! - 1)}`); }
        out.push(`</${self.name}>`);
    }
}

// Text with marks in place of the characters that mean something in XML.
export function escapeXml(text: str): String {
    let out = String.new();
    escapeInto(text, true, &mut out);
    return out;
}

function escapeInto(text: str, isAttribute: bool, out: &mut String): void {
    let start: usize = 0;
    for (const i of 0..text.length) {
        const mark = match (text[i]) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' if (isAttribute) => "&quot;",
            // Readers turn these into spaces otherwise.
            '\n' if (isAttribute) => "&#10;",
            '\t' if (isAttribute) => "&#9;",
            '\r' => "&#13;",
            _ => "",
        };
        // Other control characters cannot be a part of XML at all.
        const isForbidden = text[i] < 0x20 && text[i] != '\n' && text[i] != '\t' && text[i] != '\r';
        if (mark.isEmpty() && !isForbidden) { continue; }
        out.push(text[start..i]);
        out.push(isForbidden ? "\u{FFFD}" : mark);
        start = i + 1;
    }
    out.push(text[start..]);
}

// Read a document and return its outermost element. Comments and processing
// instructions are left out, and so is the space that puts elements on their own
// lines.
export function parseXml(text: str): Result<XmlElement, XmlError> {
    let reader = XmlReader { text: text.stripPrefix("\u{FEFF}") ?? text, at: 0 };
    return reader.document();
}

struct XmlReader {
    text: str;
    at: usize;

    function fail<T>(self: &XmlReader, message: str): Result<T, XmlError> {
        const before = self.text[..self.at];
        const start = match (before.lastIndexOf("\n")) { Some(at) => at + 1, None => 0 };
        const line = before.bytes().iterate().filter((byte) => **byte == '\n').count() + 1;
        return Err(XmlError { message: message.toString(), line: line, column: before[start..].chars().count() + 1 });
    }

    function rest(self: &XmlReader): str { return self.text[self.at..]; }

    function take(self: &mut XmlReader, mark: str): bool {
        const isThere = self.rest().startsWith(mark);
        if (isThere) { self.at += mark.length; }
        return isThere;
    }

    function skipSpace(self: &mut XmlReader): bool {
        const start = self.at;
        while (self.at < self.text.length && isSpace(self.text[self.at])) { self.at += 1; }
        return self.at > start;
    }

    // Skip up to the end of a mark, which has to come.
    function skipTo(self: &mut XmlReader, end: str, what: str): Result<str, XmlError> {
        const found = self.text.indexOfFrom(end, self.at);
        if (found == null) { return self.fail(`this ${what} has no end`); }
        const inner = self.text[self.at..found];
        self.at = found + end.length;
        return Ok(inner);
    }

    function name(self: &mut XmlReader): Result<str, XmlError> {
        const start = self.at;
        while (self.at < self.text.length) {
            const byte = self.text[self.at];
            const isLetter = byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte == '_' || byte == ':' || byte >= 0x80;
            const isInner = byte >= '0' && byte <= '9' || byte == '-' || byte == '.';
            if (!isLetter && !(isInner && self.at > start)) { break; }
            self.at += 1;
        }
        return self.at == start ? self.fail("expected a name") : Ok(self.text[start..self.at]);
    }

    function document(self: &mut XmlReader): Result<XmlElement, XmlError> {
        if (self.rest().startsWith("<?xml")) {
            const head = self.skipTo("?>", "declaration")?;
            // The text was already decoded, but a wrong promise means that it
            // was not.
            const isKnown = !head.contains("encoding") || ["utf-8", "us-ascii"].iterate().some((name) => head.toLowerAscii().contains(*name));
            if (!isKnown) { return self.fail("only UTF-8 is supported"); }
        }
        self.between()?;
        if (self.take("<!DOCTYPE")) {
            const start = self.at;
            while (self.at < self.text.length && self.text[self.at] != '>') {
                if (self.text[self.at] == '[') { return self.fail("documents that define entities are not supported"); }
                self.at += 1;
            }
            if (!self.take(">")) {
                self.at = start;
                return self.fail("this document type has no end");
            }
            self.between()?;
        }
        if (!self.take("<")) { return self.fail("expected an element"); }
        const root = self.element()?;
        self.between()?;
        return self.at < self.text.length ? self.fail("expected the end of the document") : Ok(root);
    }

    // Skip what is allowed outside of the outermost element.
    function between(self: &mut XmlReader): Result<void, XmlError> {
        while (true) {
            self.skipSpace();
            if (!self.aside()?) { return Ok(); }
        }
        return Ok();
    }

    // Skip a comment or an instruction. Returns whether there was one.
    function aside(self: &mut XmlReader): Result<bool, XmlError> {
        if (self.take("<!--")) {
            self.skipTo("-->", "comment")?;
            return Ok(true);
        }
        if (self.take("<?")) {
            self.skipTo("?>", "instruction")?;
            return Ok(true);
        }
        return Ok(false);
    }

    // The name and the attributes of an element after its "<", and whether it
    // has no contents.
    function opening(self: &mut XmlReader): Result<(XmlElement, bool), XmlError> {
        let element = XmlElement.new(self.name()?);
        while (true) {
            const hasSpace = self.skipSpace();
            if (self.take("/>")) { return Ok((element, true)); }
            if (self.take(">")) { return Ok((element, false)); }
            if (self.at == self.text.length) { return self.fail(`the element '${element.name}' has no end`); }
            if (!hasSpace) { return self.fail("expected a space, '>', or '/>'"); }
            const name = self.name()?;
            if (element.attribute(name) != null) { return self.fail(`the attribute '${name}' is there twice`); }
            self.skipSpace();
            if (!self.take("=")) { return self.fail("expected '='"); }
            self.skipSpace();
            const quote = self.take("\"") ? "\"" : self.take("'") ? "'" : "";
            if (quote.isEmpty()) { return self.fail("expected a value in quotes"); }
            const end = self.text.indexOfFrom(quote, self.at);
            if (end == null) { return self.fail("this value has no end"); }
            const value = self.decode(end, true)?;
            self.at += 1;
            element.attributes.push((name.toString(), value));
        }
        return self.fail("expected an element");
    }

    // An element after its "<". Those that are open wait in a list and not on
    // the stack.
    function element(self: &mut XmlReader): Result<XmlElement, XmlError> {
        const (first, isEmpty) = self.opening()?;
        if (isEmpty) { return Ok(first); }
        let open = Vector.from([first]);
        let text = String.new();
        // Whether the text is more than a line break between elements.
        let isSolid = false;
        while (true) {
            const next = self.text.indexOfFrom("<", self.at);
            if (next == null) { return self.fail(`the element '${open.last()!.name}' has no end`); }
            if (next > self.at) {
                const part = self.text[self.at..next];
                if (!part.contains("\n") || !part.bytes().every((byte) => isSpace(*byte))) { isSolid = true; }
                text.push(self.decode(next, false)?);
            }
            if (self.aside()?) { continue; }
            if (self.take("<![CDATA[")) {
                text.push(normalized(self.skipTo("]]>", "text")?));
                isSolid = true;
                continue;
            }
            if (isSolid) { open[open.length - 1].addText(&text); }
            const spaces = isSolid ? String.new() : text.clone();
            text.clear();
            isSolid = false;
            if (self.take("</")) {
                const start = self.at;
                const name = self.name()?;
                if (name != open.last()!.name) {
                    self.at = start;
                    return self.fail(`expected the end of '${open.last()!.name}', found '${name}'`);
                }
                self.skipSpace();
                if (!self.take(">")) { return self.fail("expected '>'"); }
                let done = open.pop()!;
                // An element with nothing but space probably means it.
                if (done.children.isEmpty() && !spaces.isEmpty()) { done.addText(&spaces); }
                if (open.isEmpty()) { return Ok(done); }
                open[open.length - 1].add(done);
                continue;
            }
            self.take("<");
            const (element, isEmpty) = self.opening()?;
            if (isEmpty) {
                open[open.length - 1].add(element);
            } else {
                if (open.length == DEPTH_LIMIT) { return self.fail("elements are nested too deeply"); }
                open.push(element);
            }
        }
        return self.fail("expected an element");
    }

    // Read text up to a position, and replace the marks for characters.
    function decode(self: &mut XmlReader, end: usize, isAttribute: bool): Result<String, XmlError> {
        let out = String.new();
        while (self.at < end) {
            const part = self.text[self.at..end];
            const stop = part.indexOf("&") ?? part.length;
            const plain = part[..stop];
            if (isAttribute) {
                if (plain.contains("<")) { return self.fail("'<' cannot be a part of a value, write '&lt;'"); }
                // Any kind of space is one, unless a mark stands for it.
                out.push(normalized(plain).replace("\n", " ").replace("\t", " "));
            } else {
                out.push(normalized(plain));
            }
            self.at += stop;
            if (self.at == end) { break; }
            const close = part[stop..].indexOf(";");
            if (close == null) { return self.fail("'&' begins a mark such as '&amp;', write that for the sign itself"); }
            const mark = part[stop + 1..stop + close];
            const letter = decodeMark(mark);
            if (letter == null) { return self.fail(`unknown mark '&${mark};'`); }
            out.pushChar(letter!);
            self.at += close + 1;
        }
        return Ok(out);
    }
}

function isSpace(byte: u8): bool {
    return byte == ' ' || byte == '\n' || byte == '\t' || byte == '\r';
}

// Every kind of line break counts as the same one.
function normalized(text: str): String {
    return text.contains("\r") ? text.replace("\r\n", "\n").replace("\r", "\n") : text.toString();
}

function decodeMark(mark: str): u32 | null {
    const named: u32 = match (mark) { "amp" => '&' as u32, "lt" => '<' as u32, "gt" => '>' as u32, "quot" => '"' as u32, "apos" => '\'' as u32, _ => 0 };
    if (named != 0) { return Some(named); }
    const digits = mark.stripPrefix("#");
    if (digits == null || digits!.length > 10) { return null; }
    const hex = digits!.stripPrefix("x");
    const number = hex == null ? digits!.parseU64() : hex!.parseU64Base(16);
    if (number == null) { return null; }
    const isAllowed = number! >= 0x20 && number! < 0xD800 || number! >= 0xE000 && number! <= 0x10FFFF && number! != 0xFFFE && number! != 0xFFFF
        || number! == 9 || number! == 10 || number! == 13;
    return isAllowed ? Some(number! as u32) : null;
}
