import { byteAt } from "std/bytes";

export function scalarType(source: &ByteBuffer, start: i32, end: i32): i32 {
    const length = end - start;
    if (length == 3 && byteAt(source, start) == 105) {
        const first = byteAt(source, start + 1);
        const second = byteAt(source, start + 2);
        if (first == 51 && second == 50) { return 2; }
        if (first == 54 && second == 52) { return 3; }
    }
    if (length == 4 && byteAt(source, start + 3) == 108
        && byteAt(source, start + 1) == 111 && byteAt(source, start + 2) == 111
        && byteAt(source, start) == 98) { return 1; }
    if (length == 4 && byteAt(source, start) == 118 && byteAt(source, start + 1) == 111
        && byteAt(source, start + 2) == 105 && byteAt(source, start + 3) == 100) { return 0; }
    if (length == 5 && byteAt(source, start) == 99 && byteAt(source, start + 1) == 95
        && byteAt(source, start + 2) == 105 && byteAt(source, start + 3) == 110
        && byteAt(source, start + 4) == 116) { return 2; }
    return -1;
}

export function integer(type: i32): bool {
    return type == 2 || type == 3;
}

export struct IntegerLiteral {
    valid: bool;
    value: i64;
}

export function literal(source: &ByteBuffer, start: i32, end: i32, type: i32, negative: bool): IntegerLiteral {
    let lower: i64 = -9223372036854775807;
    if (type == 2) { lower = -2147483647; }
    if (negative) { lower = lower - 1; }
    let value: i64 = 0;
    let position = start;
    while (position < end) {
        const digit = (byteAt(source, position) - 48) as i64;
        if (value < lower / 10) { return IntegerLiteral { valid: false, value: 0 }; }
        value = value * 10;
        if (value < lower + digit) { return IntegerLiteral { valid: false, value: 0 }; }
        value = value - digit;
        position = position + 1;
    }
    if (!negative) { value = -value; }
    return IntegerLiteral { valid: true, value: value };
}
