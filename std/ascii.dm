// Kinds of characters, for programs that read text byte by byte. Bytes above
// 127 belong to other alphabets and are of no kind here.
//
//     while (at < text.length && isDigit(text[at])) { at += 1; }

export function isDigit(byte: u8): bool { return byte >= '0' && byte <= '9'; }

export function isHexDigit(byte: u8): bool {
    return isDigit(byte) || byte >= 'a' && byte <= 'f' || byte >= 'A' && byte <= 'F';
}

export function isLower(byte: u8): bool { return byte >= 'a' && byte <= 'z'; }

export function isUpper(byte: u8): bool { return byte >= 'A' && byte <= 'Z'; }

export function isLetter(byte: u8): bool { return isLower(byte) || isUpper(byte); }

export function isLetterOrDigit(byte: u8): bool { return isLetter(byte) || isDigit(byte); }

// A space, a tab, or a character that ends a line or page.
export function isSpace(byte: u8): bool { return byte == ' ' || byte >= 9 && byte <= 13; }

// Neither a letter, a digit, a space, nor a control character.
export function isPunctuation(byte: u8): bool { return byte > ' ' && byte < 127 && !isLetterOrDigit(byte); }

export function isControl(byte: u8): bool { return byte < ' ' || byte == 127; }

// Other bytes stay as they are.
export function toLower(byte: u8): u8 { return isUpper(byte) ? byte + 32 : byte; }

export function toUpper(byte: u8): u8 { return isLower(byte) ? byte - 32 : byte; }

// The value of a digit, also of those above 9 in a base of up to 36, such as 11
// for 'b', or null.
export function digitValue(byte: u8, base: u32 = 10): u32 | null {
    const value = if (isDigit(byte)) { byte - '0' } else if (isLetter(byte)) { toLower(byte) - 'a' + 10 } else { return null; };
    return value as u32 < base ? Some(value as u32) : null;
}
