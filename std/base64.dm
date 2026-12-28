import { byteAt, byteLength, pushByte, truncateBytes } from "std/bytes";

function symbol(value: i32): i32 {
    if (value < 26) { return 65 + value; }
    if (value < 52) { return 97 + value - 26; }
    if (value < 62) { return 48 + value - 52; }
    if (value == 62) { return 43; }
    return 47;
}

function digit(byte: i32): i32 {
    if (byte >= 65 && byte <= 90) { return byte - 65; }
    if (byte >= 97 && byte <= 122) { return byte - 97 + 26; }
    if (byte >= 48 && byte <= 57) { return byte - 48 + 52; }
    if (byte == 43) { return 62; }
    if (byte == 47) { return 63; }
    return -1;
}

// Append padded base64 using the standard alphabet.
export function appendBase64(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    if ((length + 2) / 3 * 4 > 1048576 - byteLength(output)) { return false; }
    let pos = 0;
    while (pos < length) {
        const a = byteAt(input, pos);
        let b = 0;
        let c = 0;
        const remaining = length - pos;
        if (remaining > 1) { b = byteAt(input, pos + 1); }
        if (remaining > 2) { c = byteAt(input, pos + 2); }
        pushByte(output, symbol(a / 4));
        pushByte(output, symbol(a % 4 * 16 + b / 16));
        if (remaining > 1) { pushByte(output, symbol(b % 16 * 4 + c / 64)); }
        else { pushByte(output, 61); }
        if (remaining > 2) { pushByte(output, symbol(c % 64)); }
        else { pushByte(output, 61); }
        pos = pos + 3;
    }
    return true;
}

function decode(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    if (length % 4 != 0) { return false; }
    let pos = 0;
    while (pos < length) {
        const a = digit(byteAt(input, pos));
        const b = digit(byteAt(input, pos + 1));
        const third = byteAt(input, pos + 2);
        const fourth = byteAt(input, pos + 3);
        if (a < 0 || b < 0) { return false; }
        let count = 3;
        let c = 0;
        let d = 0;
        if (third == 61) {
            if (fourth != 61 || pos + 4 != length || b % 16 != 0) { return false; }
            count = 1;
        } else {
            c = digit(third);
            if (c < 0) { return false; }
            if (fourth == 61) {
                if (pos + 4 != length || c % 4 != 0) { return false; }
                count = 2;
            } else {
                d = digit(fourth);
                if (d < 0) { return false; }
            }
        }
        if (count > 1048576 - byteLength(output)) { return false; }
        pushByte(output, a * 4 + b / 16);
        if (count > 1) { pushByte(output, b % 16 * 16 + c / 4); }
        if (count > 2) { pushByte(output, c % 4 * 64 + d); }
        pos = pos + 4;
    }
    return true;
}

// Require canonical padding and unused bits. Leave output intact on failure.
export function decodeBase64(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const start = byteLength(output);
    if (decode(&input, &mut output)) { return true; }
    truncateBytes(output, start);
    return false;
}
