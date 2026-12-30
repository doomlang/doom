import { byteAt, byteLength, pushByte } from "std/bytes";

export struct Utf8Scalar {
    valid: bool;
    value: i32;
    next: i32;
}

function invalid(offset: i32): Utf8Scalar {
    return Utf8Scalar { valid: false, value: 0, next: offset };
}

function width(value: i32): i32 {
    if (value < 0 || value > 1114111 || (value >= 55296 && value <= 57343)) { return 0; }
    if (value < 128) { return 1; }
    if (value < 2048) { return 2; }
    if (value < 65536) { return 3; }
    return 4;
}

// Decode one Unicode scalar at a byte offset. On failure, next keeps that offset.
export function nextScalar(bytes: &ByteBuffer, offset: i32): Utf8Scalar {
    const length = byteLength(bytes);
    if (offset < 0 || offset >= length) { return invalid(offset); }
    const first = byteAt(bytes, offset);
    if (first < 128) { return Utf8Scalar { valid: true, value: first, next: offset + 1 }; }

    let size = 0;
    let value = 0;
    if (first >= 194 && first <= 223) {
        size = 2;
        value = first - 192;
    } else if (first >= 224 && first <= 239) {
        size = 3;
        value = first - 224;
    } else if (first >= 240 && first <= 244) {
        size = 4;
        value = first - 240;
    }
    if (size == 0 || size > length - offset) { return invalid(offset); }
    let i = 1;
    while (i < size) {
        const continuation = byteAt(bytes, offset + i);
        if (continuation < 128 || continuation >= 192) { return invalid(offset); }
        value = value * 64 + continuation - 128;
        i = i + 1;
    }
    if (width(value) != size) { return invalid(offset); }
    return Utf8Scalar { valid: true, value: value, next: offset + size };
}

// Return the first malformed sequence's leading byte, or -1 on success.
export function firstInvalidOffset(bytes: &ByteBuffer): i32 {
    const length = byteLength(bytes);
    let offset = 0;
    while (offset < length) {
        if (byteAt(bytes, offset) < 128) {
            offset = offset + 1;
        } else {
            const decoded = nextScalar(&bytes, offset);
            if (!decoded.valid) { return offset; }
            offset = decoded.next;
        }
    }
    return -1;
}

export function validUtf8Bytes(bytes: &ByteBuffer): bool {
    return firstInvalidOffset(&bytes) == -1;
}

// Append the shortest UTF-8 encoding of a scalar, or leave output unchanged.
export function appendScalar(value: i32, output: &mut ByteBuffer): bool {
    const size = width(value);
    if (size == 0 || size > 1048576 - byteLength(output)) { return false; }
    if (size == 1) {
        pushByte(output, value);
        return true;
    }
    if (size == 2) {
        pushByte(output, 192 + value / 64);
    } else if (size == 3) {
        pushByte(output, 224 + value / 4096);
    } else {
        pushByte(output, 240 + value / 262144);
        pushByte(output, 128 + (value / 4096) % 64);
    }
    if (size >= 3) { pushByte(output, 128 + (value / 64) % 64); }
    pushByte(output, 128 + (value % 64));
    return true;
}
