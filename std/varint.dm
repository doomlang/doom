import { byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { appendBytes } from "std/buffer";

export struct Varint {
    valid: bool;
    value: i64;
    next: i32;
}

function invalid(offset: i32): Varint {
    return Varint { valid: false, value: 0, next: offset };
}

function readVarint(input: &ByteBuffer, offset: i32, signed: bool): Varint {
    const length = byteLength(input);
    if (offset < 0 || offset >= length) { return invalid(offset); }

    let value: i64 = 0;
    let scale: i64 = 1;
    let pos = offset;
    let previous: i64 = 0;
    while (pos < length) {
        const word = byteAt(input, pos);
        const digit = (word % 128) as i64;
        const index = pos - offset;
        if (word < 128) {
            if (index > 0) {
                if (digit == 0 && (!signed || previous < 64)) { return invalid(offset); }
                if (signed && digit == 127 && previous >= 64) { return invalid(offset); }
            }
            if (index == 9) {
                // Nine groups hold the low 63 bits. Only sign extension fits.
                if (digit == 127) { value = value + -9223372036854775808; }
                else if (digit != 0) { return invalid(offset); }
            } else if (signed && digit >= 64) {
                value = value + (digit - 128) * scale;
            } else {
                value = value + digit * scale;
            }
            return Varint { valid: true, value: value, next: pos + 1 };
        }
        if (index == 9 || (index == 8 && !signed)) { return invalid(offset); }
        value = value + digit * scale;
        if (index < 8) { scale = scale * 128; }
        previous = digit;
        pos = pos + 1;
    }
    return invalid(offset);
}

// Decode canonical unsigned LEB128 values in the nonnegative i64 range.
export function readULEB128(input: &ByteBuffer, offset: i32): Varint {
    return readVarint(&input, offset, false);
}

// Decode canonical signed LEB128 across the full i64 range.
export function readSLEB128(input: &ByteBuffer, offset: i32): Varint {
    return readVarint(&input, offset, true);
}

function appendVarint(value: i64, output: &mut ByteBuffer, signed: bool): bool {
    const encoded = newBuffer();
    let remaining = value;
    while (true) {
        let digit = remaining % 128;
        remaining = remaining / 128;
        if (digit < 0) {
            digit = digit + 128;
            remaining = remaining - 1;
        }
        if ((remaining == 0 && (!signed || digit < 64))
            || (signed && remaining == -1 && digit >= 64)) {
            pushByte(encoded, digit as i32);
            return appendBytes(&encoded, &mut output);
        }
        pushByte(encoded, (digit + 128) as i32);
    }
    return false;
}

export function appendULEB128(value: i64, output: &mut ByteBuffer): bool {
    return value >= 0 && appendVarint(value, &mut output, false);
}

export function appendSLEB128(value: i64, output: &mut ByteBuffer): bool {
    return appendVarint(value, &mut output, true);
}
