import { byteAt, byteLength, pushI32LE, setI32LE, truncateBytes } from "std/bytes";

export struct VectorItem {
    valid: bool;
    value: i32;
}

// A vector stores signed i32 values as four little-endian bytes per element.
export function vectorLength(vector: &ByteBuffer): i32 {
    const size = byteLength(vector);
    if (size % 4 != 0) { return -1; }
    return size / 4;
}

export function vectorGet(vector: &ByteBuffer, index: i32): VectorItem {
    const length = vectorLength(&vector);
    if (index < 0 || index >= length) { return VectorItem { valid: false, value: 0 }; }
    const offset = index * 4;
    let value = (byteAt(vector, offset) as i64)
        + (byteAt(vector, offset + 1) as i64) * 256
        + (byteAt(vector, offset + 2) as i64) * 65536
        + (byteAt(vector, offset + 3) as i64) * 16777216;
    if (value >= 2147483648) { value = value - 4294967296; }
    return VectorItem { valid: true, value: value as i32 };
}

export function vectorPush(vector: &mut ByteBuffer, value: i32): bool {
    const length = vectorLength(&vector);
    if (length < 0 || length >= 262144) { return false; }
    pushI32LE(vector, value);
    return true;
}

export function vectorSet(vector: &mut ByteBuffer, index: i32, value: i32): bool {
    const length = vectorLength(&vector);
    if (index < 0 || index >= length) { return false; }
    setI32LE(vector, index * 4, value);
    return true;
}

export function vectorPop(vector: &mut ByteBuffer): VectorItem {
    const last = vectorLength(&vector) - 1;
    const item = vectorGet(&vector, last);
    if (item.valid) { truncateBytes(vector, last * 4); }
    return item;
}

export function vectorSwap(vector: &mut ByteBuffer, left: i32, right: i32): bool {
    const lhs = vectorGet(&vector, left);
    const rhs = vectorGet(&vector, right);
    if (!lhs.valid || !rhs.valid) { return false; }
    setI32LE(vector, left * 4, rhs.value);
    setI32LE(vector, right * 4, lhs.value);
    return true;
}

export function vectorClear(vector: &mut ByteBuffer): void {
    truncateBytes(vector, 0);
}
