import { byteAt, byteLength, pushByte, truncateBytes } from "std/bytes";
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

function readString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer): JsonString {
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
            if (!appendScalar(value, &mut output)) { return result(2, escape); }
        } else if (byte < 128) {
            if (byteLength(output) == 1048576) { return result(2, pos); }
            pushByte(output, byte);
            pos = pos + 1;
        } else {
            const scalar = nextScalar(&input, pos);
            if (!scalar.valid || scalar.next > end) { return result(1, pos); }
            if (!appendRange(&input, pos, scalar.next, &mut output)) { return result(2, pos); }
            pos = scalar.next;
        }
    }
    return result(1, pos);
}

// Decode a string token. Status 1 locates malformed input, and status 2
// indicates insufficient space. On success next points past the closing quote.
export function readJsonString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer): JsonString {
    const saved = byteLength(output);
    const decoded = readString(&input, start, end, &mut output);
    if (decoded.status != 0) { truncateBytes(output, saved); }
    return decoded;
}
