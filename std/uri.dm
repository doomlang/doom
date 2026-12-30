// Percent-encoding and URI parsing from RFC 3986.
const DIGITS = "0123456789ABCDEF";

function isUnreserved(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte >= '0' && byte <= '9'
        || byte == '-' || byte == '.' || byte == '_' || byte == '~';
}

// Encode text for use as one component, such as a query value.
export function encodeComponent(text: str): String {
    let out = String.withCapacity(text.length);
    for (const byte of text.bytes()) {
        if (isUnreserved(*byte)) {
            out.pushAscii(*byte);
        } else {
            out.push("%");
            out.pushAscii(DIGITS[byte >> 4]);
            out.pushAscii(DIGITS[byte & 15]);
        }
    }
    return out;
}

// Returns null for malformed escapes and text that is not UTF-8.
export function decodeComponent(text: str): String | null {
    let bytes = Vector<u8>.withCapacity(text.length);
    let i: usize = 0;
    while (i < text.length) {
        if (text[i] != '%') {
            bytes.push(text[i]);
            i += 1;
            continue;
        }
        if (i + 2 >= text.length || text[i + 1] >= 128 || text[i + 2] >= 128) { return null; }
        const value = text[i + 1..i + 3].parseU64Base(16);
        if (value == null) { return null; }
        bytes.push(value as u8);
        i += 3;
    }
    return String.fromUtf8(&bytes);
}

// The parts of a URI, still encoded. Absent parts are null.
export struct Uri {
    scheme: str | null;
    user: str | null;
    host: str | null;
    port: u16 | null;
    path: str;
    query: str | null;
    fragment: str | null;

    function parse(text: str): Uri | null {
        for (const byte of text.bytes()) { if (*byte <= 32 || *byte == 127) { return null; } }
        let uri = Uri { scheme: null, user: null, host: null, port: null, path: "", query: null, fragment: null };
        let rest = text;
        const hash = rest.indexOf("#");
        if (hash != null) {
            uri.fragment = rest[hash + 1..];
            rest = rest[..hash];
        }
        const question = rest.indexOf("?");
        if (question != null) {
            uri.query = rest[question + 1..];
            rest = rest[..question];
        }
        const colon = rest.indexOf(":");
        if (colon != null && !rest[..colon].contains("/")) {
            const scheme = rest[..colon];
            if (!isScheme(scheme)) { return null; }
            uri.scheme = scheme;
            rest = rest[colon + 1..];
        }
        if (rest.startsWith("//")) {
            const end = rest.indexOfFrom("/", 2) ?? rest.length;
            let authority = rest[2..end];
            rest = rest[end..];
            const at = authority.lastIndexOf("@");
            if (at != null) {
                uri.user = authority[..at];
                authority = authority[at + 1..];
            }
            const bracket = authority.lastIndexOf("]") ?? 0;
            const separator = authority.lastIndexOf(":");
            if (separator != null && separator >= bracket) {
                const digits = authority[separator + 1..];
                if (digits.length > 0) {
                    const port = digits.parseU64();
                    if (port == null || port > 65535) { return null; }
                    uri.port = port as u16;
                }
                authority = authority[..separator];
            }
            uri.host = authority;
        }
        uri.path = rest;
        return uri;
    }

    // Decoded pairs of a query such as "a=1&b=2". Plus signs mean spaces.
    function parameters(self: &Uri): Vector<(String, String)> {
        let out = Vector<(String, String)>.new();
        for (const part of (self.query ?? "").split("&")) {
            if (part.length == 0) { continue; }
            const at = part.indexOf("=") ?? part.length;
            const name = decodeComponent(&part[..at].replace("+", " "));
            const value = decodeComponent(&part[(at + 1).min(part.length)..].replace("+", " "));
            if (name != null && value != null) { out.push((name!, value!)); }
        }
        return out;
    }
}

function isScheme(text: str): bool {
    for (const i of 0..text.length) {
        const byte = text[i];
        const letter = byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z';
        const other = byte >= '0' && byte <= '9' || byte == '+' || byte == '-' || byte == '.';
        if (!letter && (i == 0 || !other)) { return false; }
    }
    return text.length > 0;
}
