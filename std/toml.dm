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

// Decode one single-line TOML basic or literal string, including its quotes.
// Return the end offset on success or -(offending offset + 1) on failure.
export function decodeTomlString(input: &ByteBuffer, start: i32, end: i32, output: &mut ByteBuffer): i32 {
    if (start < 0 || start > 1048576 || end > byteLength(input) || end < start + 2) { return -1; }
    const quote = byteAt(input, start);
    if ((quote != 34 && quote != 39) || byteAt(input, end - 1) != quote) { return -start - 1; }
    const buffer = newBuffer();
    let pos = start + 1;
    while (pos < end - 1) {
        const c = byteAt(input, pos);
        if (c == quote || (c < 32 && c != 9) || c == 127) { return -pos - 1; }
        if (c == 92 && quote == 34) {
            pos = pos + 1;
            if (pos == end - 1) { return -pos - 1; }
            const escape = byteAt(input, pos);
            if (escape == 117 || escape == 85) {
                let digits = 4;
                if (escape == 85) { digits = 8; }
                if (digits > end - pos - 2) { return -pos - 1; }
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
