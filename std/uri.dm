import { byteAt, byteLength, pushByte, truncateBytes } from "std/bytes";

function unreserved(byte: i32): bool {
    return (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
        || (byte >= 48 && byte <= 57) || byte == 45 || byte == 46 || byte == 95 || byte == 126;
}

function hexDigit(value: i32): i32 {
    if (value < 10) { return 48 + value; }
    return 55 + value;
}

function hexValue(byte: i32): i32 {
    if (byte >= 48 && byte <= 57) { return byte - 48; }
    if (byte >= 65 && byte <= 70) { return byte - 55; }
    if (byte >= 97 && byte <= 102) { return byte - 87; }
    return -1;
}

// Escape arbitrary bytes for use as one URI component.
export function appendUriComponent(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    let needed = length;
    let i = 0;
    while (i < length) {
        if (!unreserved(byteAt(input, i))) { needed = needed + 2; }
        i = i + 1;
    }
    if (needed > 1048576 - byteLength(output)) { return false; }
    i = 0;
    while (i < length) {
        const byte = byteAt(input, i);
        if (unreserved(byte)) { pushByte(output, byte); }
        else {
            pushByte(output, 37);
            pushByte(output, hexDigit(byte / 16));
            pushByte(output, hexDigit(byte % 16));
        }
        i = i + 1;
    }
    return true;
}

function decode(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    let i = 0;
    while (i < length) {
        let byte = byteAt(input, i);
        if (byte == 37) {
            if (length - i < 3) { return false; }
            const high = hexValue(byteAt(input, i + 1));
            const low = hexValue(byteAt(input, i + 2));
            if (high < 0 || low < 0) { return false; }
            byte = high * 16 + low;
            i = i + 2;
        }
        if (byteLength(output) == 1048576) { return false; }
        pushByte(output, byte);
        i = i + 1;
    }
    return true;
}

// Decode percent escapes once. Ordinary bytes, including '+', pass through.
export function decodeUriComponent(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const start = byteLength(output);
    if (decode(&input, &mut output)) { return true; }
    truncateBytes(output, start);
    return false;
}
