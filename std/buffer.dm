import { byteAt, byteLength, pushByte } from "std/bytes";

export function bytesEqual(left: &ByteBuffer, right: &ByteBuffer): bool {
    const length = byteLength(left);
    if (length != byteLength(right)) { return false; }
    let i = 0;
    while (i < length) {
        if (byteAt(left, i) != byteAt(right, i)) { return false; }
        i = i + 1;
    }
    return true;
}

export function startsWithBytes(bytes: &ByteBuffer, prefix: &ByteBuffer): bool {
    const length = byteLength(prefix);
    if (length > byteLength(bytes)) { return false; }
    let i = 0;
    while (i < length) {
        if (byteAt(bytes, i) != byteAt(prefix, i)) { return false; }
        i = i + 1;
    }
    return true;
}

export function endsWithBytes(bytes: &ByteBuffer, suffix: &ByteBuffer): bool {
    const length = byteLength(suffix);
    const start = byteLength(bytes) - length;
    if (start < 0) { return false; }
    let i = 0;
    while (i < length) {
        if (byteAt(bytes, start + i) != byteAt(suffix, i)) { return false; }
        i = i + 1;
    }
    return true;
}

// Return -1 for a missing byte or invalid input.
export function findByte(bytes: &ByteBuffer, value: i32, start: i32): i32 {
    if (start < 0 || value < 0 || value > 255) { return -1; }
    const length = byteLength(bytes);
    let i = start;
    while (i < length) {
        if (byteAt(bytes, i) == value) { return i; }
        i = i + 1;
    }
    return -1;
}

export function lastByteIndex(bytes: &ByteBuffer, value: i32): i32 {
    if (value < 0 || value > 255) { return -1; }
    let i = byteLength(bytes) - 1;
    while (i >= 0) {
        if (byteAt(bytes, i) == value) { return i; }
        i = i - 1;
    }
    return -1;
}

// Append a half-open range. Failure leaves the destination unchanged.
export function appendRange(bytes: &ByteBuffer, begin: i32, end: i32, output: &mut ByteBuffer): bool {
    if (begin < 0 || end < begin || end > byteLength(bytes)
        || end - begin > 1048576 - byteLength(output)) { return false; }
    let i = begin;
    while (i < end) {
        pushByte(output, byteAt(bytes, i));
        i = i + 1;
    }
    return true;
}

export function appendBytes(bytes: &ByteBuffer, output: &mut ByteBuffer): bool {
    return appendRange(&bytes, 0, byteLength(bytes), &mut output);
}

export function repeatByte(value: i32, count: i32, output: &mut ByteBuffer): bool {
    if (value < 0 || value > 255 || count < 0 || count > 1048576 - byteLength(output)) { return false; }
    let i = 0;
    while (i < count) {
        pushByte(output, value);
        i = i + 1;
    }
    return true;
}
