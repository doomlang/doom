import { byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { appendBytes } from "std/buffer";
import { appendScalar, validUtf8Bytes } from "std/utf8";

function hexValue(byte: i32): i32 {
    if (byte >= 48 && byte <= 57) { return byte - 48; }
    if (byte >= 65 && byte <= 70) { return byte - 55; }
    if (byte >= 97 && byte <= 102) { return byte - 87; }
    return -1;
}

function escapedByte(byte: i32): i32 {
    if (byte == 34 || byte == 92) { return byte; }
    if (byte == 98) { return 8; }
    if (byte == 116) { return 9; }
    if (byte == 110) { return 10; }
    if (byte == 102) { return 12; }
    if (byte == 114) { return 13; }
    return -1;
}

function newlineEnd(input: &ByteBuffer, pos: i32, end: i32): i32 {
    if (pos >= end) { return pos; }
    const c = byteAt(input, pos);
    if (c == 10) { return pos + 1; }
    if (c == 13 && pos + 1 < end && byteAt(input, pos + 1) == 10) { return pos + 2; }
    return pos;
}

export function tomlMultiline(input: &ByteBuffer, start: i32, end: i32): bool {
    if (start < 0 || end < 3 || end > byteLength(input) || start > end - 3) { return false; }
    const quote = byteAt(input, start);
    return (quote == 34 || quote == 39) && byteAt(input, start + 1) == quote && byteAt(input, start + 2) == quote;
}

// Scan a quoted token. Escapes and Unicode are checked by decodeTomlString.
export function tomlStringEnd(input: &ByteBuffer, start: i32, end: i32): i32 {
    if (start < 0 || end > byteLength(input) || start >= end) { return -1; }
    const quote = byteAt(input, start);
    if (quote != 34 && quote != 39) { return -start - 1; }
    const multiline = tomlMultiline(&input, start, end);
    let pos = start + 1;
    if (multiline) { pos = start + 3; }
    while (pos < end) {
        const c = byteAt(input, pos);
        if (c == quote) {
            if (!multiline) { return pos + 1; }
            const first = pos;
            while (pos < end && byteAt(input, pos) == quote) { pos = pos + 1; }
            if (pos - first > 5) { return -first - 6; }
            if (pos - first >= 3) { return pos; }
        } else {
            if (!multiline && (c == 10 || c == 13)) { return -pos - 1; }
            if (c == 92 && quote == 34) {
                pos = pos + 1;
                if (pos == end || (!multiline && (byteAt(input, pos) == 13 || byteAt(input, pos) == 10))) {
                    return -pos - 1;
                }
            }
            pos = pos + 1;
        }
    }
    return -pos - 1;
}

function continuationEnd(input: &ByteBuffer, begin: i32, end: i32): i32 {
    let pos = begin;
    while (pos < end && (byteAt(input, pos) == 32 || byteAt(input, pos) == 9)) { pos = pos + 1; }
    const next = newlineEnd(&input, pos, end);
    if (next == pos) { return begin; }
    pos = next;
    while (pos < end) {
        const newline = newlineEnd(&input, pos, end);
        if (newline > pos) { pos = newline; }
        else if (byteAt(input, pos) == 32 || byteAt(input, pos) == 9) { pos = pos + 1; }
        else { break; }
    }
    return pos;
}

// Decode one basic or literal TOML string, including its quotes.
// Return the end offset on success or -(offending offset + 1) on failure.
export function decodeTomlString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer): i32 {
    const scanned = tomlStringEnd(&input, start, end);
    if (scanned < 0) { return scanned; }
    if (scanned != end) { return -scanned - 1; }
    const quote = byteAt(input, start);
    const multiline = tomlMultiline(&input, start, end);
    const buffer = newBuffer();
    let pos = start + 1;
    let stop = end - 1;
    if (multiline) {
        stop = end - 3;
        pos = newlineEnd(&input, start + 3, stop);
    }
    while (pos < stop) {
        const c = byteAt(input, pos);
        const newline = newlineEnd(&input, pos, stop);
        if (multiline && newline > pos) {
            pushByte(buffer, 10);
            pos = newline;
            continue;
        }
        if ((c < 32 && c != 9) || c == 127) { return -pos - 1; }
        if (c == 92 && quote == 34) {
            pos = pos + 1;
            if (pos == stop) { return -pos - 1; }
            if (multiline) {
                const next = continuationEnd(&input, pos, stop);
                if (next > pos) { pos = next; continue; }
            }
            const escape = byteAt(input, pos);
            if (escape == 117 || escape == 85) {
                let digits = 4;
                if (escape == 85) { digits = 8; }
                if (digits > stop - pos - 1) { return -pos - 1; }
                const opening = pos;
                let scalar: i64 = 0;
                while (digits > 0) {
                    pos = pos + 1;
                    const digit = hexValue(byteAt(input, pos));
                    if (digit < 0) { return -pos - 1; }
                    scalar = scalar * 16 + (digit as i64);
                    digits = digits - 1;
                }
                if (scalar > 1114111 || !appendScalar(scalar as i32, &mut buffer)) { return -opening - 1; }
            } else {
                const value = escapedByte(escape);
                if (value < 0) { return -pos - 1; }
                pushByte(buffer, value);
            }
        } else { pushByte(buffer, c); }
        pos = pos + 1;
    }
    if (!validUtf8Bytes(&buffer) || !appendBytes(&buffer, &mut output)) { return -start - 1; }
    return end;
}
