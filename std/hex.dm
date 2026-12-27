import { byteAt, byteLength, pushByte, truncateBytes } from "std/bytes";

function hexDigit(nibble: i32): i32 {
    if (nibble < 10) { return 48 + nibble; }
    return 87 + nibble;
}

function hexValue(byte: i32): i32 {
    if (byte >= 48 && byte <= 57) { return byte - 48; }
    if (byte >= 65 && byte <= 70) { return byte - 55; }
    if (byte >= 97 && byte <= 102) { return byte - 87; }
    return -1;
}

// Append two lowercase ASCII hex digits per byte.
export function appendHex(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    if (length > (1048576 - byteLength(output)) / 2) { return false; }
    let i = 0;
    while (i < length) {
        const byte = byteAt(input, i);
        pushByte(output, hexDigit(byte / 16));
        pushByte(output, hexDigit(byte % 16));
        i = i + 1;
    }
    return true;
}

// Accept upper- or lowercase ASCII hex digits and preserve output on failure.
export function decodeHex(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    const start = byteLength(output);
    if (length % 2 != 0 || length / 2 > 1048576 - start) { return false; }
    let i = 0;
    while (i < length) {
        const high = hexValue(byteAt(input, i));
        const low = hexValue(byteAt(input, i + 1));
        if (high < 0 || low < 0) {
            truncateBytes(output, start);
            return false;
        }
        pushByte(output, high * 16 + low);
        i = i + 2;
    }
    return true;
}
