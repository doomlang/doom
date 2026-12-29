import { isSpace } from "std/ascii";
import { findByte } from "std/buffer";
import { byteAt, byteLength, pushByte } from "std/bytes";

export struct TextRange {
    begin: i32;
    end: i32;
}

export struct LinePosition {
    valid: bool;
    line: i32;
    column: i32;
}

// Locate a byte offset after start. Each LF starts a new line.
// Both coordinates are one-based and the column counts bytes.
export function linePosition(text: &ByteBuffer, start: i32, offset: i32): LinePosition {
    if (start < 0 || offset < start || offset > byteLength(text)) {
        return LinePosition { valid: false, line: 0, column: 0 };
    }
    let line = 1;
    let lineStart = start;
    let i = start;
    while (i < offset) {
        if (byteAt(text, i) == 10) {
            line = line + 1;
            lineStart = i + 1;
        }
        i = i + 1;
    }
    return LinePosition { valid: true, line: line, column: offset - lineStart + 1 };
}

export function asciiUpper(byte: i32): i32 {
    if (byte >= 97 && byte <= 122) { return byte - 32; }
    return byte;
}

export function asciiLower(byte: i32): i32 {
    if (byte >= 65 && byte <= 90) { return byte + 32; }
    return byte;
}

export function trimAscii(text: &ByteBuffer): TextRange {
    let begin = 0;
    let end = byteLength(text);
    while (begin < end && isSpace(byteAt(text, begin))) { begin = begin + 1; }
    while (end > begin && isSpace(byteAt(text, end - 1))) { end = end - 1; }
    return TextRange { begin: begin, end: end };
}

export function equalAsciiFold(left: &ByteBuffer, right: &ByteBuffer): bool {
    const length = byteLength(left);
    if (length != byteLength(right)) { return false; }
    let i = 0;
    while (i < length) {
        if (asciiLower(byteAt(left, i)) != asciiLower(byteAt(right, i))) { return false; }
        i = i + 1;
    }
    return true;
}

function appendCase(text: &ByteBuffer, output: &mut ByteBuffer, upper: bool): bool {
    const length = byteLength(text);
    if (length > 1048576 - byteLength(output)) { return false; }
    let i = 0;
    while (i < length) {
        const byte = byteAt(text, i);
        if (upper) { pushByte(output, asciiUpper(byte)); }
        else { pushByte(output, asciiLower(byte)); }
        i = i + 1;
    }
    return true;
}

export function appendUpperAscii(text: &ByteBuffer, output: &mut ByteBuffer): bool {
    return appendCase(&text, &mut output, true);
}

export function appendLowerAscii(text: &ByteBuffer, output: &mut ByteBuffer): bool {
    return appendCase(&text, &mut output, false);
}

// Return the range before the next delimiter, or the remaining input.
export function fieldRange(text: &ByteBuffer, delimiter: i32, start: i32): TextRange {
    const length = byteLength(text);
    if (start < 0 || start > length || delimiter < 0 || delimiter > 255) {
        return TextRange { begin: -1, end: -1 };
    }
    let end = findByte(&text, delimiter, start);
    if (end < 0) { end = length; }
    return TextRange { begin: start, end: end };
}
