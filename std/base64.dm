// Base64 from RFC 4648, in the standard and the URL-safe alphabet.
const STANDARD = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

function encodeWith(bytes: []u8, alphabet: str, pad: bool): String {
    let out = String.withCapacity((bytes.length + 2) / 3 * 4);
    let i: usize = 0;
    while (i < bytes.length) {
        const count = (bytes.length - i).min(3);
        let group = (bytes[i] as u32) << 16;
        if (count > 1) { group |= (bytes[i + 1] as u32) << 8; }
        if (count > 2) { group |= bytes[i + 2] as u32; }
        for (const n of 0..4) {
            if (n <= count as i32) {
                out.pushAscii(alphabet[(group >> (18 - 6 * n)) & 63]);
            } else if (pad) {
                out.push("=");
            }
        }
        i += 3;
    }
    return out;
}

export function encode(bytes: []u8): String {
    return encodeWith(bytes, STANDARD, true);
}

// Without padding, for use in URLs and file names.
export function encodeUrl(bytes: []u8): String {
    return encodeWith(bytes, URL, false);
}

function value(byte: u8): u32 | null {
    if (byte >= 'A' && byte <= 'Z') { return (byte - 'A') as u32; }
    if (byte >= 'a' && byte <= 'z') { return (byte - 'a') as u32 + 26; }
    if (byte >= '0' && byte <= '9') { return (byte - '0') as u32 + 52; }
    if (byte == '+' || byte == '-') { return 62; }
    if (byte == '/' || byte == '_') { return 63; }
    return null;
}

// Decode either alphabet, with or without padding. Returns null for
// malformed input, including nonzero unused bits.
export function decode(text: str): Vector<u8> | null {
    let end = text.length;
    while (end > 0 && text[end - 1] == '=' && text.length - end < 2) { end -= 1; }
    if (end != text.length && text.length % 4 != 0 || end % 4 == 1) { return null; }
    let out = Vector<u8>.withCapacity(end * 3 / 4);
    let bits: u32 = 0;
    let count: u32 = 0;
    for (const i of 0..end) {
        const next = value(text[i]);
        if (next == null) { return null; }
        bits = (bits << 6 | next) & 0xFFFF;
        count += 6;
        if (count >= 8) {
            count -= 8;
            out.push((bits >> count & 255) as u8);
        }
    }
    if ((bits & ((1 as u32 << count) - 1)) != 0) { return null; }
    return out;
}
