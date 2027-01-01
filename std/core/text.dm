import { Clone, Display, Equal, Hashable, Iterator, Ordered } from "./interfaces.dm";
import { bitCast, pointerRead, sliceFrom, wrappingSub } from "./intrinsics.dm";
import { hashWords } from "./numbers.dm";
import { String } from "../string.dm";

extern "C" {
    function doom_rt_find(text: *const u8, length: usize, wanted: *const u8, count: usize): usize;
}

// Offset of the first occurrence, or the length without one.
export function findBytes(bytes: []u8, wanted: []u8): usize {
    return unsafe { doom_rt_find(bytes.pointer, bytes.length, wanted.pointer, wanted.length) };
}

// A fast hash for maps, which depends on a seed. `std/hash` has hashes that
// other programs know.
export function hashBytes(bytes: []u8, seed: u64): u64 {
    let state = seed ^ bytes.length as u64;
    let rest = bytes;
    while (rest.length > 16) {
        state = hashWords(wordAt(rest, 0), wordAt(rest, 8), state);
        rest = rest[16..];
    }
    // The last parts may overlap.
    const count = rest.length;
    if (count >= 8) { return hashWords(wordAt(rest, 0), wordAt(rest, count - 8), state); }
    if (count >= 4) { return hashWords(halfAt(rest, 0), halfAt(rest, count - 4), state); }
    if (count == 0) { return hashWords(0, 0, state); }
    return hashWords(rest[0] as u64 | rest[count / 2] as u64 << 8 | rest[count - 1] as u64 << 16, 0, state);
}

function halfAt(bytes: []u8, at: usize): u64 {
    const part = &bytes[at..at + 4];
    return unsafe { bitCast<[u8; 4], u32>(pointerRead(part.pointer as *const [u8; 4])) } as u64;
}

// Eight bytes in the order of the machine.
export function wordAt(bytes: []u8, at: usize): u64 {
    const part = &bytes[at..at + 8];
    return unsafe { bitCast<[u8; 8], u64>(pointerRead(part.pointer as *const [u8; 8])) };
}

// Turn 26 letters into those of the other case. Characters outside of ASCII
// consist of bytes above 127, so this never touches them.
function otherCase(text: str, first: u8): String {
    const out = String.from(text);
    const bytes = out.asStr().pointer as *mut u8;
    for (const i of 0..out.length) { unsafe { bytes[i] ^= wrappingSub(bytes[i], first) < 26 ? 32 : 0; } }
    return out;
}

function continuation(bytes: []u8, index: usize): bool {
    return index < bytes.length && (bytes[index] & 0xC0) == 0x80;
}

// Byte length of the valid UTF-8 character at an index, or zero.
export function utf8Width(bytes: []u8, index: usize): usize {
    const lead = bytes[index];
    if (lead < 0x80) { return 1; }
    if (lead < 0xC2 || lead > 0xF4 || !continuation(bytes, index + 1)) { return 0; }
    if (lead < 0xE0) { return 2; }
    const second = bytes[index + 1];
    if (!continuation(bytes, index + 2)) { return 0; }
    if (lead < 0xF0) {
        if (lead == 0xE0 && second < 0xA0 || lead == 0xED && second > 0x9F) { return 0; }
        return 3;
    }
    if (!continuation(bytes, index + 3)) { return 0; }
    if (lead == 0xF0 && second < 0x90 || lead == 0xF4 && second > 0x8F) { return 0; }
    return 4;
}

// Offset of the first malformed sequence, or null for valid text.
export function invalidUtf8Offset(bytes: []u8): usize | null {
    let index: usize = 0;
    while (index < bytes.length) {
        // Most text is ASCII, which has no byte with the highest bit.
        while (bytes.length - index >= 8 && (wordAt(bytes, index) & 0x8080808080808080) == 0) { index += 8; }
        if (index == bytes.length) { return null; }
        const width = utf8Width(bytes, index);
        if (width == 0) { return index; }
        index += width;
    }
    return null;
}

export function isUtf8(bytes: []u8): bool {
    return invalidUtf8Offset(bytes) == null;
}

function isSpace(byte: u8): bool {
    return byte == ' ' || byte >= 9 && byte <= 13;
}

extend str implements Clone, Display, Equal, Ordered, Hashable {
    function clone(self: &str): str {
        return *self;
    }

    function format(self: &str, out: &mut String): void {
        out.push(*self);
    }

    function equals(self: &str, other: &str): bool {
        return *self == *other;
    }

    function compare(self: &str, other: &str): i32 {
        return *self < *other ? -1 : *self > *other ? 1 : 0;
    }

    function hash(self: &str, seed: u64): u64 {
        return hashBytes(self.bytes(), seed);
    }

    function isEmpty(self: str): bool {
        return self.length == 0;
    }

    function bytes(self: str): []u8 {
        return unsafe { sliceFrom(self.pointer, self.length) };
    }

    function toString(self: &str): String {
        return String.from(*self);
    }

    function startsWith(self: str, prefix: str): bool {
        if (prefix.length > self.length) { return false; }
        for (const i of 0..prefix.length) {
            if (self[i] != prefix[i]) { return false; }
        }
        return true;
    }

    function endsWith(self: str, suffix: str): bool {
        if (suffix.length > self.length) { return false; }
        const start = self.length - suffix.length;
        for (const i of 0..suffix.length) {
            if (self[start + i] != suffix[i]) { return false; }
        }
        return true;
    }

    // Byte offset of the first match at or after a position.
    function indexOfFrom(self: str, needle: str, start: usize): usize | null {
        if (start > self.length) { return null; }
        const at = start + findBytes(self.bytes()[start..], needle.bytes());
        return at + needle.length <= self.length ? Some(at) : null;
    }

    function indexOf(self: str, needle: str): usize | null {
        return self.indexOfFrom(needle, 0);
    }

    function lastIndexOf(self: str, needle: str): usize | null {
        if (needle.length > self.length) { return null; }
        let at = self.length - needle.length + 1;
        while (at > 0) {
            at -= 1;
            let i: usize = 0;
            while (i < needle.length && self[at + i] == needle[i]) { i += 1; }
            if (i == needle.length) { return at; }
        }
        return null;
    }

    function contains(self: str, needle: str): bool {
        return self.indexOf(needle) != null;
    }

    // Remove ASCII whitespace from both ends.
    function trim(self: str): str {
        return self.trimStart().trimEnd();
    }

    function trimStart(self: str): str {
        let start: usize = 0;
        while (start < self.length && isSpace(self[start])) { start += 1; }
        return self[start..];
    }

    function trimEnd(self: str): str {
        let end = self.length;
        while (end > 0 && isSpace(self[end - 1])) { end -= 1; }
        return self[..end];
    }

    function stripPrefix(self: str, prefix: str): str | null {
        return self.startsWith(prefix) ? Some(self[prefix.length..]) : null;
    }

    function stripSuffix(self: str, suffix: str): str | null {
        return self.endsWith(suffix) ? Some(self[..self.length - suffix.length]) : null;
    }

    // Iterate over the pieces between separators. Empty pieces are kept.
    @caller
    function split(self: str, separator: str): Split {
        assert(separator.length > 0, "separator must not be empty");
        return Split { text: self, separator: separator, done: false };
    }

    // Iterate over the pieces between all characters that pass a test, such as
    // `text.splitWhere((c) => c == ',' || c == ';')`. Empty pieces are kept.
    function splitWhere(self: str, test: (u32) => bool): SplitWhere {
        return SplitWhere { text: self, test: test, done: false };
    }

    // The parts before and after the first separator, or null without one.
    function splitOnce(self: str, separator: str): (str, str) | null {
        const at = self.indexOf(separator);
        return at == null ? null : Some((self[..at!], self[at! + separator.length..]));
    }

    // Iterate over the pieces between runs of spaces and line breaks.
    function words(self: str): Words {
        return Words { text: self };
    }

    // Whether texts are equal apart from the case of ASCII letters.
    function equalsIgnoreCase(self: str, other: str): bool {
        if (self.length != other.length) { return false; }
        for (const i of 0..self.length) {
            if (lowerAscii(self[i]) != lowerAscii(other[i])) { return false; }
        }
        return true;
    }

    // Iterate over lines without their LF or CRLF endings.
    function lines(self: str): Lines {
        return Lines { text: self };
    }

    // Iterate over Unicode scalar values.
    function chars(self: str): Chars {
        return Chars { bytes: self.bytes(), offset: 0 };
    }

    // This text followed by another.
    function concat(self: str, other: str): String {
        return `${self}${other}`;
    }

    function replace(self: str, from: str, to: str): String {
        let out = String.new();
        let first = true;
        for (const piece of self.split(from)) {
            if (!first) { out.push(to); }
            first = false;
            out.push(piece);
        }
        return out;
    }

    function repeat(self: str, count: usize): String {
        let out = String.withCapacity(self.length * count);
        if (count == 0) { return out; }
        out.push(self);
        // Copying what is there already doubles it.
        while (out.length < self.length * count) {
            const part = out.length.min(self.length * count - out.length);
            out.pushOwn(part);
        }
        return out;
    }

    function toUpperAscii(self: str): String { return otherCase(self, 'a'); }

    function toLowerAscii(self: str): String { return otherCase(self, 'A'); }

    // Fill up to a width counted in Unicode scalar values.
    function padStart(self: str, width: usize, fill: str = " "): String {
        let out = String.new();
        const count = self.chars().count();
        for (const _ of count..width.max(count)) { out.push(fill); }
        out.push(self);
        return out;
    }

    function padEnd(self: str, width: usize, fill: str = " "): String {
        let out = String.from(self);
        const count = self.chars().count();
        for (const _ of count..width.max(count)) { out.push(fill); }
        return out;
    }

    // Parse a decimal integer with an optional sign.
    function parseI64(self: str): i64 | null {
        const negative = self.startsWith("-");
        const digits = negative || self.startsWith("+") ? self[1..] : self;
        if (digits.length == 0) { return null; }
        let value: i64 = 0;
        for (const byte of digits.bytes()) {
            if (byte < '0' || byte > '9') { return null; }
            // Accumulate toward the minimum, which has the larger magnitude.
            const scaled = value.checkedMul(10);
            if (scaled == null) { return null; }
            const next = scaled!.checkedSub((byte - '0') as i64);
            if (next == null) { return null; }
            value = next!;
        }
        if (negative) { return value; }
        return (0 as i64).checkedSub(value);
    }

    function parseU64(self: str): u64 | null {
        return self.parseU64Base(10);
    }

    // Parse digits in a base from 2 to 36 without a sign or prefix.
    function parseU64Base(self: str, base: u32): u64 | null {
        if (self.length == 0) { return null; }
        let value: u64 = 0;
        for (const byte of self.bytes()) {
            const digit = digitValue(byte);
            if (digit >= base) { return null; }
            const scaled = value.checkedMul(base as u64);
            if (scaled == null) { return null; }
            const next = scaled!.checkedAdd(digit as u64);
            if (next == null) { return null; }
            value = next!;
        }
        return value;
    }

    // Parse an integer of any type, as in `text.parseInteger<u8>()`. It can start
    // with a sign, and has digits in a base from 2 to 36. Null when the number does
    // not fit.
    function parseInteger<T extends Integer>(self: str, base: u32 = 10): T | null {
        const negative = self.startsWith("-");
        const digits = negative || self.startsWith("+") ? self[1..] : self;
        if (digits.length == 0) { return null; }
        // Bases above 10 and digits fit into every type of integer.
        const factor = base as T;
        let value = 0 as T;
        for (const byte of digits.bytes()) {
            const digit = digitValue(byte);
            if (digit >= base) { return null; }
            const scaled = value.checkedMul(factor) ?? return null;
            value = (negative ? scaled.checkedSub(digit as T) : scaled.checkedAdd(digit as T)) ?? return null;
        }
        return value;
    }

    function parseI32(self: str): i32 | null {
        const value = self.parseI64();
        if (value == null || value! < -2147483648 || value! > 2147483647) { return null; }
        return value! as i32;
    }

    // Parse decimal notation with an optional fraction and exponent.
    function parseF64(self: str): f64 | null {
        const bytes = self.bytes();
        let at: usize = 0;
        if (at < bytes.length && (bytes[at] == '-' || bytes[at] == '+')) { at += 1; }
        const whole = skipDigits(bytes, at);
        let digits = whole - at;
        at = whole;
        if (at < bytes.length && bytes[at] == '.') {
            const fraction = skipDigits(bytes, at + 1);
            digits += fraction - at - 1;
            at = fraction;
        }
        if (digits == 0) { return null; }
        if (at < bytes.length && (bytes[at] == 'e' || bytes[at] == 'E')) {
            at += 1;
            if (at < bytes.length && (bytes[at] == '-' || bytes[at] == '+')) { at += 1; }
            const exponent = skipDigits(bytes, at);
            if (exponent == at) { return null; }
            at = exponent;
        }
        if (at != bytes.length || bytes.length > 500) { return null; }
        return unsafe { doom_rt_parse_f64(self.pointer, self.length) };
    }
}

extern "C" {
    function doom_rt_parse_f64(text: *const u8, length: usize): f64;
}

function skipDigits(bytes: []u8, start: usize): usize {
    let at = start;
    while (at < bytes.length && bytes[at] >= '0' && bytes[at] <= '9') { at += 1; }
    return at;
}

function digitValue(byte: u8): u32 {
    if (byte >= '0' && byte <= '9') { return (byte - '0') as u32; }
    if (byte >= 'a' && byte <= 'z') { return (byte - 'a') as u32 + 10; }
    if (byte >= 'A' && byte <= 'Z') { return (byte - 'A') as u32 + 10; }
    return 99;
}

function lowerAscii(byte: u8): u8 {
    return byte >= 'A' && byte <= 'Z' ? byte + 32 : byte;
}

export struct Words implements Iterator<str> {
    private text: str;

    function next(self: &mut Words): str | null {
        const text = self.text.trimStart();
        if (text.isEmpty()) { return null; }
        let end: usize = 0;
        while (end < text.length && !isSpace(text[end])) { end += 1; }
        self.text = text[end..];
        return text[..end];
    }
}

export struct Split implements Iterator<str> {
    private text: str;
    private separator: str;
    private done: bool;

    function next(self: &mut Split): str | null {
        if (self.done) { return null; }
        const text = self.text;
        const at = text.indexOf(self.separator);
        if (at == null) {
            self.done = true;
            return text;
        }
        self.text = text[at! + self.separator.length..];
        return text[..at!];
    }
}

export struct SplitWhere implements Iterator<str> {
    private text: str;
    private test: (u32) => bool;
    private done: bool;

    function next(self: &mut SplitWhere): str | null {
        if (self.done) { return null; }
        const text = self.text;
        let rest = text.chars();
        let end: usize = 0;
        while (rest.next() is Some(character)) {
            const after = rest.offset;
            if ((self.test)(character)) {
                self.text = text[after..];
                return text[..end];
            }
            end = after;
        }
        self.done = true;
        return text;
    }
}

export struct Lines implements Iterator<str> {
    private text: str;

    function next(self: &mut Lines): str | null {
        const text = self.text;
        if (text.length == 0) { return null; }
        const at = text.indexOf("\n");
        if (at == null) {
            self.text = "";
            return text;
        }
        self.text = text[at! + 1..];
        const line = text[..at!];
        return line.stripSuffix("\r") ?? line;
    }
}

export struct Chars implements Iterator<u32> {
    private bytes: []u8;
    readonly offset: usize;

    function next(self: &mut Chars): u32 | null {
        const at = self.offset;
        if (at >= self.bytes.length) { return null; }
        const lead = self.bytes[at] as u32;
        if (lead < 0x80) {
            self.offset = at + 1;
            return lead;
        }
        const width: usize = lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4;
        let value = lead < 0xE0 ? lead & 31 : lead < 0xF0 ? lead & 15 : lead & 7;
        for (const i of 1..width) { value = (value << 6) | (self.bytes[at + i] & 63) as u32; }
        self.offset = at + width;
        return value;
    }

    // Number of remaining scalar values.
    function count(self: Chars): usize {
        let count: usize = 0;
        for (const byte of self.bytes[self.offset..]) {
            if ((byte & 0xC0) != 0x80) { count += 1; }
        }
        return count;
    }
}
