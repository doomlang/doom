export function isSpace(byte: i32): bool {
    return byte == 32 || byte == 9 || byte == 10 || byte == 13;
}

export function isDigit(byte: i32): bool {
    return byte >= 48 && byte <= 57;
}

export function isIdentifierStart(byte: i32): bool {
    return byte == 95 || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122);
}

export function isIdentifierContinue(byte: i32): bool {
    return isIdentifierStart(byte) || isDigit(byte);
}
