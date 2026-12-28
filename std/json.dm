import { byteAt, byteLength, pushByte, pushI32LE, setI32LE, truncateBytes } from "std/bytes";
import { readU32LE } from "std/binary";
import { appendRange } from "std/buffer";
import { appendScalar, nextScalar } from "std/utf8";

function hexDigit(value: i32): i32 {
    if (value < 10) { return 48 + value; }
    return 87 + value;
}

function escapedWidth(byte: i32): i32 {
    if (byte == 34 || byte == 92) { return 2; }
    if (byte < 32) { return 6; }
    return 1;
}

// Quote a UTF-8 byte range. Invalid input or insufficient space preserves output.
export function appendJsonString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer): bool {
    if (start < 0 || end < start || end > byteLength(input)) { return false; }
    const available = 1048576 - byteLength(output);
    let needed = 2;
    let pos = start;
    while (pos < end) {
        const byte = byteAt(input, pos);
        if (byte < 128) {
            needed = needed + escapedWidth(byte);
            pos = pos + 1;
        } else {
            const scalar = nextScalar(&input, pos);
            if (!scalar.valid || scalar.next > end) { return false; }
            needed = needed + scalar.next - pos;
            pos = scalar.next;
        }
        if (needed > available) { return false; }
    }
    if (needed > available) { return false; }

    pushByte(output, 34);
    pos = start;
    while (pos < end) {
        const byte = byteAt(input, pos);
        const width = escapedWidth(byte);
        if (width > 1) { pushByte(output, 92); }
        if (width == 6) {
            pushByte(output, 117);
            pushByte(output, 48);
            pushByte(output, 48);
            pushByte(output, hexDigit(byte / 16));
            pushByte(output, hexDigit(byte % 16));
        } else {
            pushByte(output, byte);
        }
        pos = pos + 1;
    }
    pushByte(output, 34);
    return true;
}

export struct JsonString {
    status: i32;
    next: i32;
}

function result(status: i32, next: i32): JsonString {
    return JsonString { status: status, next: next };
}

function hexValue(byte: i32): i32 {
    if (byte >= 48 && byte <= 57) { return byte - 48; }
    if (byte >= 65 && byte <= 70) { return byte - 55; }
    if (byte >= 97 && byte <= 102) { return byte - 87; }
    return -1;
}

function codeUnit(input: &ByteBuffer, start: i32, end: i32): i32 {
    if (end - start < 4) { return -1; }
    let value = 0;
    let i = start;
    while (i < start + 4) {
        const digit = hexValue(byteAt(input, i));
        if (digit < 0) { return -1; }
        value = value * 16 + digit;
        i = i + 1;
    }
    return value;
}

function escapedByte(byte: i32): i32 {
    if (byte == 34 || byte == 47 || byte == 92) { return byte; }
    if (byte == 98) { return 8; }
    if (byte == 102) { return 12; }
    if (byte == 110) { return 10; }
    if (byte == 114) { return 13; }
    if (byte == 116) { return 9; }
    return -1;
}

function readString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer, decode: bool): JsonString {
    if (start < 0 || end <= start || end > byteLength(input) || byteAt(input, start) != 34) {
        return result(1, start);
    }
    let pos = start + 1;
    while (pos < end) {
        const byte = byteAt(input, pos);
        if (byte == 34) { return result(0, pos + 1); }
        if (byte < 32) { return result(1, pos); }
        if (byte == 92) {
            const escape = pos;
            pos = pos + 1;
            if (pos == end) { return result(1, escape); }
            const kind = byteAt(input, pos);
            let value = escapedByte(kind);
            pos = pos + 1;
            if (kind == 117) {
                value = codeUnit(&input, pos, end);
                if (value < 0 || (value >= 56320 && value <= 57343)) { return result(1, escape); }
                pos = pos + 4;
                if (value >= 55296 && value <= 56319) {
                    if (end - pos < 6 || byteAt(input, pos) != 92 || byteAt(input, pos + 1) != 117) {
                        return result(1, escape);
                    }
                    const low = codeUnit(&input, pos + 2, end);
                    if (low < 56320 || low > 57343) { return result(1, pos); }
                    value = 65536 + (value - 55296) * 1024 + low - 56320;
                    pos = pos + 6;
                }
            }
            if (value < 0) { return result(1, escape); }
            if (decode && !appendScalar(value, &mut output)) { return result(2, escape); }
        } else if (byte < 128) {
            if (decode) {
                if (byteLength(output) == 1048576) { return result(2, pos); }
                pushByte(output, byte);
            }
            pos = pos + 1;
        } else {
            const scalar = nextScalar(&input, pos);
            if (!scalar.valid || scalar.next > end) { return result(1, pos); }
            if (decode && !appendRange(&input, pos, scalar.next, &mut output)) { return result(2, pos); }
            pos = scalar.next;
        }
    }
    return result(1, pos);
}

// Decode a string token. Status 1 locates malformed input, and status 2
// indicates insufficient space. On success next points past the closing quote.
export function readJsonString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer): JsonString {
    const saved = byteLength(output);
    const decoded = readString(&input, start, end, &mut output, true);
    if (decoded.status != 0) { truncateBytes(output, saved); }
    return decoded;
}

export struct JsonNode {
    kind: i32;
    start: i32;
    end: i32;
    next: i32;
}

// Return a preorder record. Containers' next indices skip all descendants.
export function jsonNodeAt(tree: &ByteBuffer, index: i32): JsonNode {
    if (index < 0 || index >= byteLength(tree) / 16) {
        return JsonNode { kind: 0, start: 0, end: 0, next: 0 };
    }
    const offset = index * 16;
    return JsonNode {
        kind: readU32LE(&tree, offset).value as i32,
        start: readU32LE(&tree, offset + 4).value as i32,
        end: readU32LE(&tree, offset + 8).value as i32,
        next: readU32LE(&tree, offset + 12).value as i32,
    };
}

function skipSpace(input: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (pos < end) {
        const c = byteAt(input, pos);
        if (c != 32 && c != 9 && c != 10 && c != 13) { break; }
        pos = pos + 1;
    }
    return pos;
}

function digitAt(input: &ByteBuffer, pos: i32, end: i32): bool {
    if (pos == end) { return false; }
    const c = byteAt(input, pos);
    return c >= 48 && c <= 57;
}

function digits(input: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (digitAt(&input, pos, end)) { pos = pos + 1; }
    return pos;
}

function numberEnd(input: &ByteBuffer, start: i32, end: i32): JsonString {
    let pos = start;
    if (byteAt(input, pos) == 45) { pos = pos + 1; }
    if (!digitAt(&input, pos, end)) { return result(1, pos); }
    if (byteAt(input, pos) == 48) {
        pos = pos + 1;
        if (digitAt(&input, pos, end)) { return result(1, pos); }
    } else { pos = digits(&input, pos, end); }

    if (pos < end && byteAt(input, pos) == 46) {
        pos = pos + 1;
        if (!digitAt(&input, pos, end)) { return result(1, pos); }
        pos = digits(&input, pos, end);
    }
    if (pos < end && (byteAt(input, pos) == 69 || byteAt(input, pos) == 101)) {
        pos = pos + 1;
        if (pos < end && (byteAt(input, pos) == 43 || byteAt(input, pos) == 45)) { pos = pos + 1; }
        if (!digitAt(&input, pos, end)) { return result(1, pos); }
        pos = digits(&input, pos, end);
    }
    return result(0, pos);
}

function literalEnd(input: &ByteBuffer, start: i32, end: i32, word: i64, size: i32): JsonString {
    let i = 0;
    let suffix = word;
    while (i < size) {
        if (start + i == end || byteAt(input, start + i) != (suffix % 128) as i32) {
            return result(1, start + i);
        }
        suffix = suffix / 128;
        i = i + 1;
    }
    return result(0, start + size);
}

function finishNode(tree: &mut ByteBuffer, offset: i32, kind: i32, start: i32, parsed: JsonString): JsonString {
    if (parsed.status != 0) { return parsed; }
    setI32LE(tree, offset, kind);
    setI32LE(tree, offset + 4, start);
    setI32LE(tree, offset + 8, parsed.next);
    setI32LE(tree, offset + 12, byteLength(tree) / 16);
    return parsed;
}

function stringNode(input: &ByteBuffer, start: i32, end: i32, tree: &mut ByteBuffer): JsonString {
    const parsed = readString(&input, start, end, &mut tree, false);
    if (parsed.status != 0) { return parsed; }
    const offset = byteLength(tree);
    if (offset > 1048560) { return result(2, start); }
    pushI32LE(tree, 3);
    pushI32LE(tree, start);
    pushI32LE(tree, parsed.next);
    pushI32LE(tree, offset / 16 + 1);
    return parsed;
}

function containerEnd(input: &ByteBuffer, start: i32, end: i32, tree: &mut ByteBuffer,
                      object: bool, depth: i32): JsonString {
    let close = 93;
    if (object) { close = 125; }
    let pos = skipSpace(&input, start + 1, end);
    if (pos < end && byteAt(input, pos) == close) { return result(0, pos + 1); }
    while (pos < end) {
        if (object) {
            const key = stringNode(&input, pos, end, &mut tree);
            if (key.status != 0) { return key; }
            pos = skipSpace(&input, key.next, end);
            if (pos == end || byteAt(input, pos) != 58) { return result(1, pos); }
            pos = skipSpace(&input, pos + 1, end);
        }
        const value = valueNode(&input, pos, end, &mut tree, depth + 1);
        if (value.status != 0) { return value; }
        pos = skipSpace(&input, value.next, end);
        if (pos == end) { return result(1, pos); }
        const separator = byteAt(input, pos);
        if (separator == close) { return result(0, pos + 1); }
        if (separator != 44) { return result(1, pos); }
        pos = skipSpace(&input, pos + 1, end);
    }
    return result(1, pos);
}

function valueNode(input: &ByteBuffer, start: i32, end: i32, tree: &mut ByteBuffer, depth: i32): JsonString {
    if (start == end) { return result(1, start); }
    const first = byteAt(input, start);
    if (first == 34) { return stringNode(&input, start, end, &mut tree); }
    const offset = byteLength(tree);
    if (offset > 1048560) { return result(2, start); }
    pushI32LE(tree, 0);
    pushI32LE(tree, 0);
    pushI32LE(tree, 0);
    pushI32LE(tree, 0);
    let kind = 4;
    let parsed = result(1, start);
    if (first == 123 || first == 91) {
        if (depth >= 64) { return result(3, start); }
        const object = first == 123;
        kind = 2;
        if (object) { kind = 1; }
        parsed = containerEnd(&input, start, end, &mut tree, object, depth);
    } else if (first == 116) {
        kind = 5;
        parsed = literalEnd(&input, start, end, 213743988, 4); // true
    } else if (first == 102) {
        kind = 6;
        parsed = literalEnd(&input, start, end, 27354935526, 5); // false
    } else if (first == 110) {
        kind = 7;
        parsed = literalEnd(&input, start, end, 228276974, 4); // null
    } else if (first == 45 || digitAt(&input, start, end)) {
        parsed = numberEnd(&input, start, end);
    }
    return finishNode(&mut tree, offset, kind, start, parsed);
}

// Parse one complete JSON document from a half-open range. Append its tree
// on success, or restore the original buffer and return an error offset.
export function parseJson(input: &ByteBuffer, start: i32, end: i32, tree: &mut ByteBuffer): JsonString {
    const saved = byteLength(tree);
    if (saved % 16 != 0 || start < 0 || end < start || end > byteLength(input)) { return result(1, start); }
    let parsed = valueNode(&input, skipSpace(&input, start, end), end, &mut tree, 0);
    if (parsed.status == 0) {
        const next = skipSpace(&input, parsed.next, end);
        if (next != end) { parsed = result(1, next); }
        else { parsed = result(0, next); }
    }
    if (parsed.status != 0) { truncateBytes(tree, saved); }
    return parsed;
}
