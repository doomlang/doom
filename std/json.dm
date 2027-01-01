// JSON from RFC 8259.
import { Clone, Display, Equal, Integer } from "./core/interfaces.dm";
import { maxValue, minValue, truncate } from "./core/intrinsics.dm";
import { variantName, visitFields } from "./reflect.dm";

const MAX_DEPTH: u32 = 128;

// A JSON document. Integers keep full 64-bit precision, and objects keep
// the order of their keys.
export enum Json implements Clone, Display, Equal {
    Null,
    Bool(value: bool),
    Int(value: i64),
    Number(value: f64),
    Text(value: String),
    Array(items: Vector<Json>),
    Object(fields: Map<String, Json>),

    function object(): Json {
        return Json.Object(Map.new());
    }

    function array(): Json {
        return Json.Array(Vector.new());
    }

    function from(text: str): Json {
        return Json.Text(String.from(text));
    }

    function parse(text: str): Result<Json, JsonError> {
        // Some programs mark a file as UTF-8 with a byte order mark.
        let parser = Parser { text: text, at: text.startsWith("\u{FEFF}") ? 3 : 0, depth: 0 };
        const value = parser.value()?;
        parser.space();
        if (parser.at != text.length) { return Err(parser.error("unexpected text after the document")); }
        return Ok(value);
    }

    // Look up an object field.
    function get(self: &Json, key: str): (&Json) | null {
        return match (self) {
            Object(fields) => fields.get(key),
            _ => null,
        };
    }

    @caller
    function at(self: &Json, index: usize): &Json {
        return match (self) {
            Array(items) => items.at(index),
            _ => panic("only arrays can be indexed"),
        };
    }

    // Set a field of an object.
    @caller
    function set(self: &mut Json, key: str, value: Json): void {
        match (self) {
            Object(fields) => { fields.set(String.from(key), value); },
            _ => panic("only objects have fields"),
        }
    }

    // Append to an array.
    @caller
    function push(self: &mut Json, value: Json): void {
        match (self) {
            Array(items) => { items.push(value); },
            _ => panic("only arrays can grow"),
        }
    }

    // Number of array items or object fields.
    function count(self: &Json): usize {
        return match (self) {
            Array(items) => items.length,
            Object(fields) => fields.length,
            _ => 0,
        };
    }

    function asText(self: &Json): str | null {
        return match (self) {
            Text(value) => Some(value.asStr()),
            _ => null,
        };
    }

    function asInt(self: &Json): i64 | null {
        return match (self) {
            Int(value) => Some(*value),
            _ => null,
        };
    }

    function asNumber(self: &Json): f64 | null {
        return match (self) {
            Int(value) => Some(*value as f64),
            Number(value) => Some(*value),
            _ => null,
        };
    }

    function asBool(self: &Json): bool | null {
        return match (self) {
            Bool(value) => Some(*value),
            _ => null,
        };
    }

    function asArray(self: &Json): []Json {
        return match (self) {
            Array(items) => items.asSlice(),
            _ => [],
        };
    }

    // Compact text.
    function format(self: &Json, out: &mut String): void {
        self.write(out, 0, 0);
    }

    // Text with one item per line.
    function pretty(self: &Json, indent: usize): String {
        let out = String.new();
        self.write(&mut out, indent, 0);
        return out;
    }

    private function write(self: &Json, out: &mut String, indent: usize, depth: usize): void {
        match (self) {
            Null => { out.push("null"); },
            Bool(value) => { out.push(*value ? "true" : "false"); },
            Int(value) => { value.format(out); },
            Number(value) => {
                // JSON cannot represent the special values.
                if (value.isFinite()) { value.format(out); } else { out.push("null"); }
            },
            Text(value) => { writeJsonText(value, out); },
            Array(items) => {
                out.push("[");
                for (const i of 0..items.length) {
                    if (i != 0) { out.push(","); }
                    newLine(out, indent, depth + 1);
                    items[i].write(out, indent, depth + 1);
                }
                if (items.length != 0) { newLine(out, indent, depth); }
                out.push("]");
            },
            Object(fields) => {
                out.push("{");
                let first = true;
                for (const (key, value) of fields.iterate()) {
                    if (!first) { out.push(","); }
                    first = false;
                    newLine(out, indent, depth + 1);
                    writeJsonText(key, out);
                    out.push(indent == 0 ? ":" : ": ");
                    value.write(out, indent, depth + 1);
                }
                if (!first) { newLine(out, indent, depth); }
                out.push("}");
            },
        }
    }

    // Objects are equal regardless of the order of their fields.
    function equals(self: &Json, other: &Json): bool {
        return match ((self, other)) {
            (Null, Null) => true,
            (Bool(a), Bool(b)) => *a == *b,
            (Int(a), Int(b)) => *a == *b,
            (Number(a), Number(b)) => *a == *b,
            (Text(a), Text(b)) => *a == *b,
            (Array(a), Array(b)) => *a == *b,
            (Object(a), Object(b)) => {
                let same = a.length == b.length;
                for (const (key, value) of a.iterate()) {
                    match (b.get(key)) {
                        Some(found) => { if (*found != *value) { same = false; } },
                        None => { same = false; },
                    }
                }
                same
            },
            _ => false,
        };
    }
}

function newLine(out: &mut String, indent: usize, depth: usize): void {
    if (indent == 0) { return; }
    out.push("\n");
    for (const _ of 0..indent * depth) { out.push(" "); }
}

// Append a quoted JSON string.
export function writeJsonText(text: str, out: &mut String): void {
    out.push("\"");
    let start: usize = 0;
    for (const i of 0..text.length) {
        const byte = text[i];
        if (byte >= 32 && byte != '"' && byte != '\\') { continue; }
        out.push(text[start..i]);
        start = i + 1;
        match (byte) {
            '"' => { out.push("\\\""); },
            '\\' => { out.push("\\\\"); },
            '\n' => { out.push("\\n"); },
            '\r' => { out.push("\\r"); },
            '\t' => { out.push("\\t"); },
            _ => { out.push(byte < 16 ? `\\u000${byte.toBase(16)}` : `\\u00${byte.toBase(16)}`); },
        }
    }
    out.push(text[start..]);
    out.push("\"");
}

export struct JsonError implements Display {
    message: str;
    // Byte offset in the input.
    offset: usize;

    function format(self: &JsonError, out: &mut String): void {
        out.push(`${self.message} at offset ${self.offset}`);
    }
}

struct Parser {
    text: str;
    at: usize;
    depth: u32;

    function error(self: &Parser, message: str): JsonError {
        return JsonError { message: message, offset: self.at };
    }

    function peek(self: &Parser): u8 {
        return self.at < self.text.length ? self.text[self.at] : 0;
    }

    function space(self: &mut Parser): void {
        while (true) {
            const byte = self.peek();
            if (byte != ' ' && byte != '\n' && byte != '\r' && byte != '\t') { return; }
            self.at += 1;
        }
    }

    function word(self: &mut Parser, word: str, value: Json): Result<Json, JsonError> {
        const end = self.at + word.length;
        if (end > self.text.length || self.text.bytes()[self.at..end] != word.bytes()) {
            return Err(self.error("unexpected character"));
        }
        self.at = end;
        return Ok(value);
    }

    function value(self: &mut Parser): Result<Json, JsonError> {
        self.space();
        if (self.at == self.text.length) { return Err(self.error("unexpected end of input")); }
        return match (self.peek()) {
            '{' => self.object(),
            '[' => self.array(),
            '"' => Ok(Json.Text(self.string()?)),
            't' => self.word("true", Json.Bool(true)),
            'f' => self.word("false", Json.Bool(false)),
            'n' => self.word("null", Json.Null),
            _ => self.number(),
        };
    }

    function enter(self: &mut Parser): Result<void, JsonError> {
        self.at += 1;
        self.depth += 1;
        if (self.depth > MAX_DEPTH) { return Err(self.error("the document is nested too deeply")); }
        self.space();
        return Ok();
    }

    function array(self: &mut Parser): Result<Json, JsonError> {
        self.enter()?;
        let items = Vector<Json>.new();
        if (self.peek() != ']') {
            while (true) {
                items.push(self.value()?);
                self.space();
                if (self.peek() != ',') { break; }
                self.at += 1;
            }
        }
        if (self.peek() != ']') { return Err(self.error("expected ',' or ']'")); }
        self.at += 1;
        self.depth -= 1;
        return Ok(Json.Array(items));
    }

    function object(self: &mut Parser): Result<Json, JsonError> {
        self.enter()?;
        let fields = Map<String, Json>.new();
        if (self.peek() != '}') {
            while (true) {
                self.space();
                if (self.peek() != '"') { return Err(self.error("expected a field name")); }
                const key = self.string()?;
                self.space();
                if (self.peek() != ':') { return Err(self.error("expected ':'")); }
                self.at += 1;
                fields.set(key, self.value()?);
                self.space();
                if (self.peek() != ',') { break; }
                self.at += 1;
            }
        }
        if (self.peek() != '}') { return Err(self.error("expected ',' or '}'")); }
        self.at += 1;
        self.depth -= 1;
        return Ok(Json.Object(fields));
    }

    function digits(self: &mut Parser): bool {
        const start = self.at;
        while (self.peek() >= '0' && self.peek() <= '9') { self.at += 1; }
        return self.at > start;
    }

    function number(self: &mut Parser): Result<Json, JsonError> {
        const start = self.at;
        if (self.peek() == '-') { self.at += 1; }
        const zero = self.peek() == '0';
        const first = self.at;
        if (!self.digits()) { return Err(self.error("unexpected character")); }
        if (zero && self.at - first > 1) { return Err(self.error("numbers cannot start with zero")); }
        let isInteger = true;
        if (self.peek() == '.') {
            self.at += 1;
            isInteger = false;
            if (!self.digits()) { return Err(self.error("expected a digit")); }
        }
        if (self.peek() == 'e' || self.peek() == 'E') {
            self.at += 1;
            isInteger = false;
            if (self.peek() == '+' || self.peek() == '-') { self.at += 1; }
            if (!self.digits()) { return Err(self.error("expected a digit")); }
        }
        const text = self.text[start..self.at];
        const whole = isInteger ? text.parseI64() : null;
        if (whole != null) { return Ok(Json.Int(whole!)); }
        const value = text.parseF64().okOr(self.error("the number is too long"))?;
        // JSON has no way to write the infinity that this would become.
        return value.isFinite() ? Ok(Json.Number(value)) : Err(self.error("the number is too large"));
    }

    function hex(self: &mut Parser): Result<u32, JsonError> {
        let value: u32 = 0;
        for (const _ of 0..4) {
            const byte = self.peek();
            const digit = byte >= '0' && byte <= '9' ? byte - '0'
                : byte >= 'a' && byte <= 'f' ? byte - 'a' + 10
                : byte >= 'A' && byte <= 'F' ? byte - 'A' + 10 : 255;
            if (digit == 255) { return Err(self.error("expected four hexadecimal digits")); }
            value = value * 16 + digit as u32;
            self.at += 1;
        }
        return Ok(value);
    }

    function string(self: &mut Parser): Result<String, JsonError> {
        self.at += 1;
        let out = String.new();
        let start = self.at;
        while (true) {
            if (self.at == self.text.length) { return Err(self.error("unterminated string")); }
            const byte = self.text[self.at];
            if (byte < 32) { return Err(self.error("control characters must be escaped")); }
            if (byte != '"' && byte != '\\') {
                self.at += 1;
                continue;
            }
            out.push(self.text[start..self.at]);
            self.at += 1;
            if (byte == '"') { return Ok(out); }
            const escape = self.peek();
            self.at += 1;
            match (escape) {
                '"' => { out.push("\""); },
                '\\' => { out.push("\\"); },
                '/' => { out.push("/"); },
                'b' => { out.pushAscii(8); },
                'f' => { out.pushAscii(12); },
                'n' => { out.push("\n"); },
                'r' => { out.push("\r"); },
                't' => { out.push("\t"); },
                'u' => {
                    let scalar = self.hex()?;
                    if (scalar >= 0xD800 && scalar < 0xDC00 && self.text[self.at..].startsWith("\\u")) {
                        self.at += 2;
                        const low = self.hex()?;
                        if (low < 0xDC00 || low > 0xDFFF) { return Err(self.error("unpaired surrogate")); }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + low - 0xDC00;
                    }
                    if (scalar >= 0xD800 && scalar < 0xE000) { return Err(self.error("unpaired surrogate")); }
                    out.pushChar(scalar);
                },
                _ => {
                    self.at -= 1;
                    return Err(self.error("unknown escape"));
                },
            }
            start = self.at;
        }
        return Err(self.error("unterminated string"));
    }
}

// Converts values to JSON. Types that declare the interface without a method
// become objects with their public fields. An enum becomes the name of its
// variant, or an object from that name to the payload.
export interface ToJson {
    function toJson(self: &Self): Json {
        return fieldsToJson(self);
    }
}

struct FieldWriter {
    out: Json;

    function field<T>(self: &mut FieldWriter, name: str, value: &T): void {
        self.out.set(name, value.toJson());
    }
}

function fieldsToJson<T>(value: &T): Json {
    const variant = variantName(value);
    let writer = FieldWriter { out: Json.object() };
    visitFields(value, &mut writer);
    if (variant.length == 0) { return writer.out; }
    if (writer.out.count() == 0) { return Json.from(variant); }
    let outer = Json.object();
    outer.set(variant, writer.out);
    return outer;
}

extend<T extends Integer> T implements ToJson {
    // Numbers beyond 64-bit signed integers lose precision.
    function toJson(self: &T): Json {
        const text = `${*self}`;
        const exact = text.parseI64();
        return exact != null ? Json.Int(exact!) : Json.Number(text.parseF64() ?? 0.0);
    }
}

extend f64 implements ToJson { function toJson(self: &f64): Json { return Json.Number(*self); } }
extend f32 implements ToJson { function toJson(self: &f32): Json { return Json.Number(*self as f64); } }
extend bool implements ToJson { function toJson(self: &bool): Json { return Json.Bool(*self); } }
extend str implements ToJson { function toJson(self: &str): Json { return Json.from(*self); } }
extend String implements ToJson { function toJson(self: &String): Json { return Json.from(self); } }
extend Json implements ToJson { function toJson(self: &Json): Json { return self.clone(); } }

extend<T extends ToJson> []T implements ToJson {
    function toJson(self: &[]T): Json {
        let out = Json.array();
        for (const item of *self) { out.push(item.toJson()); }
        return out;
    }
}

extend<T extends ToJson> Vector<T> implements ToJson {
    function toJson(self: &Vector<T>): Json { return self.asSlice().toJson(); }
}

extend<T extends ToJson> Option<T> implements ToJson {
    function toJson(self: &Option<T>): Json {
        return match (self) { Some(value) => value.toJson(), None => Json.Null };
    }
}

extend<V extends ToJson> Map<String, V> implements ToJson {
    function toJson(self: &Map<String, V>): Json {
        let out = Json.object();
        for (const (key, value) of self) { out.set(key, value.toJson()); }
        return out;
    }
}

// Reads values from JSON. A struct that declares the interface without a
// method takes the fields of an object with the names of its own, and an enum
// takes what `ToJson` writes. Fields that are not known are ignored, and
// missing ones are only fine for optional values.
//
//     const user = parseJson<User>(text)?;
export interface FromJson {
    function fromJson(value: &Json): Result<Self, String>;
}

// Read a value from JSON text. Errors say what is wrong and where.
export function parseJson<T extends FromJson>(text: str): Result<T, String> {
    return Json.parse(text)?.decode<T>();
}

extend Json {
    // Read a value of another type. Errors name the place, such as
    // `users[2].age: expected a whole number, found "x"`.
    function decode<T extends FromJson>(self: &Json): Result<T, String> {
        return T.fromJson(self).mapErr((error) => (error.stripPrefix(".") ?? error.asStr()).toString());
    }

    // Read a field of an object.
    function field<T extends FromJson>(self: &Json, name: str): Result<T, String> {
        match (self) { Object(_) => {}, _ => { return Err(self.expected("an object")); } }
        const found = self.get(name);
        return match (T.fromJson(found ?? &Json.Null)) {
            Ok(value) => Ok(value),
            Err(error) => Err(found == null ? `.${name}: this field is missing` : within(&`.${name}`, &error)),
        };
    }

    // The name of a variant of an enum and the object with its payload.
    function variant(self: &Json): Result<(str, &Json), String> {
        match (self) {
            Text(name) => { return Ok((name.asStr(), self)); },
            Object(fields) if (fields.length == 1) => {
                const (name, payload) = fields.iterate().next()!;
                return Ok((name.asStr(), payload));
            },
            _ => { return Err(self.expected("the name of a variant")); },
        }
    }

    function unknownVariant(self: &Json, name: str): String {
        return `unknown variant '${name}'`;
    }

    // An error that says what a value should have been.
    function expected(self: &Json, what: str): String {
        return match (self) {
            Array(_) => `expected ${what}, found an array`,
            Object(_) => `expected ${what}, found an object`,
            _ => `expected ${what}, found ${self}`,
        };
    }
}

// Put a step in front of an error, which may start with more steps.
function within(step: str, error: str): String {
    return error.startsWith(".") || error.startsWith("[") ? `${step}${error}` : `${step}: ${error}`;
}

extend<T extends Integer> T implements FromJson {
    function fromJson(value: &Json): Result<T, String> {
        const number = match (value) {
            Int(number) => *number,
            // Such as 1e3.
            Number(number) if (number.floor() == *number && number.abs() < 9e18) => *number as i64,
            _ => { return Err(value.expected("a whole number")); },
        };
        const out = truncate<T, i64>(number);
        const fits = truncate<i64, T>(out) == number && (out < 0) == (number < 0);
        return fits ? Ok(out) : Err(`expected a number from ${minValue<T>()} to ${maxValue<T>()}, found ${number}`);
    }
}

extend f64 implements FromJson {
    function fromJson(value: &Json): Result<f64, String> {
        return value.asNumber().okOr(value).mapErr((value) => value.expected("a number"));
    }
}

extend f32 implements FromJson {
    function fromJson(value: &Json): Result<f32, String> { return f64.fromJson(value).map((number) => number as f32); }
}

extend bool implements FromJson {
    function fromJson(value: &Json): Result<bool, String> {
        return value.asBool().okOr(value).mapErr((value) => value.expected("true or false"));
    }
}

extend String implements FromJson {
    function fromJson(value: &Json): Result<String, String> {
        return match (value) { Text(text) => Ok(text.clone()), _ => Err(value.expected("a text")) };
    }
}

extend Json implements FromJson {
    function fromJson(value: &Json): Result<Json, String> { return Ok(value.clone()); }
}

extend<T extends FromJson> Vector<T> implements FromJson {
    function fromJson(value: &Json): Result<Vector<T>, String> {
        match (value) { Array(_) => {}, _ => { return Err(value.expected("an array")); } }
        const items = value.asArray();
        let out = Vector<T>.withCapacity(items.length);
        for (const i of 0..items.length) { out.push(T.fromJson(&items[i]).mapErr((error) => within(&`[${i}]`, &error))?); }
        return Ok(out);
    }
}

extend<T extends FromJson> Option<T> implements FromJson {
    function fromJson(value: &Json): Result<T | null, String> {
        return match (value) { Null => Ok(null), _ => T.fromJson(value).map((value) => Some(value)) };
    }
}

extend<V extends FromJson> Map<String, V> implements FromJson {
    function fromJson(value: &Json): Result<Map<String, V>, String> {
        let out = Map<String, V>.new();
        match (value) {
            Object(fields) => {
                for (const (key, item) of fields) { out.set(key.clone(), V.fromJson(item).mapErr((error) => within(&`.${key}`, &error))?); }
                return Ok(out);
            },
            _ => { return Err(value.expected("an object")); },
        }
    }
}
