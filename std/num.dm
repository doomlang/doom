import { byteAt, byteLength, newBuffer, pushByte } from "std/bytes";

export struct ParsedI64 {
    valid: bool;
    value: i64;
}

export struct ParsedI32 {
    valid: bool;
    value: i32;
}

// Parse a complete ASCII decimal with an optional leading sign.
export function parseI64(text: &ByteBuffer): ParsedI64 {
    const invalid = ParsedI64 { valid: false, value: 0 };
    const length = byteLength(text);
    if (length == 0) { return invalid; }
    const sign = byteAt(text, 0);
    const negative = sign == 45;
    let i = 0;
    if (negative || sign == 43) { i = 1; }
    if (i == length) { return invalid; }

    let lower: i64 = -9223372036854775807;
    if (negative) { lower = lower - 1; }
    // Accumulate negatively so the minimum signed value fits.
    let value: i64 = 0;
    while (i < length) {
        const digit = (byteAt(text, i) - 48) as i64;
        if (digit < 0 || digit > 9 || value < lower / 10) { return invalid; }
        value = value * 10;
        if (value < lower + digit) { return invalid; }
        value = value - digit;
        i = i + 1;
    }
    if (!negative) { value = -value; }
    return ParsedI64 { valid: true, value: value };
}

export function parseI32(text: &ByteBuffer): ParsedI32 {
    const parsed = parseI64(&text);
    if (!parsed.valid || parsed.value < -2147483648 || parsed.value > 2147483647) {
        return ParsedI32 { valid: false, value: 0 };
    }
    return ParsedI32 { valid: true, value: parsed.value as i32 };
}

// Append ASCII decimal. Failure leaves the destination unchanged.
export function appendI64(value: i64, output: &mut ByteBuffer): bool {
    const negative = value < 0;
    let remaining = value;
    if (!negative) { remaining = -remaining; }
    const digits = newBuffer();
    pushByte(digits, 48 - ((remaining % 10) as i32));
    remaining = remaining / 10;
    while (remaining != 0) {
        pushByte(digits, 48 - ((remaining % 10) as i32));
        remaining = remaining / 10;
    }
    if (negative) { pushByte(digits, 45); }
    let i = byteLength(digits);
    if (i > 1048576 - byteLength(output)) { return false; }
    while (i > 0) {
        i = i - 1;
        pushByte(output, byteAt(digits, i));
    }
    return true;
}

export function appendI32(value: i32, output: &mut ByteBuffer): bool {
    return appendI64(value as i64, &mut output);
}
