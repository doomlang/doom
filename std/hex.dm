// Hexadecimal text.
const DIGITS = "0123456789abcdef";

export function encode(bytes: []u8): String {
    let out = String.withCapacity(bytes.length * 2);
    for (const byte of bytes) {
        out.pushAscii(DIGITS[byte >> 4]);
        out.pushAscii(DIGITS[byte & 15]);
    }
    return out;
}

function digit(byte: u8): u8 | null {
    if (byte >= '0' && byte <= '9') { return byte - '0'; }
    if (byte >= 'a' && byte <= 'f') { return byte - 'a' + 10; }
    if (byte >= 'A' && byte <= 'F') { return byte - 'A' + 10; }
    return null;
}

// Returns null for an odd length or a character that is not a digit.
export function decode(text: str): Vector<u8> | null {
    if (text.length % 2 != 0) { return null; }
    let out = Vector<u8>.withCapacity(text.length / 2);
    let i: usize = 0;
    while (i < text.length) {
        const high = digit(text[i]);
        const low = digit(text[i + 1]);
        if (high == null || low == null) { return null; }
        out.push(high << 4 | low);
        i += 2;
    }
    return out;
}
