import { byteAt, byteLength, pushByte } from "std/bytes";

export struct BinaryWord {
    valid: bool;
    value: i64;
}

function readUnsigned(bytes: &ByteBuffer, offset: i32, width: i32, bigEndian: bool): BinaryWord {
    if (offset < 0 || offset > byteLength(bytes) - width) {
        return BinaryWord { valid: false, value: 0 };
    }
    let value: i64 = 0;
    let i = 0;
    while (i < width) {
        let index = offset + i;
        if (!bigEndian) { index = offset + width - 1 - i; }
        value = value * 256 + (byteAt(bytes, index) as i64);
        i = i + 1;
    }
    return BinaryWord { valid: true, value: value };
}

export function readU16LE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readUnsigned(&bytes, offset, 2, false);
}

export function readU16BE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readUnsigned(&bytes, offset, 2, true);
}

export function readU32LE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readUnsigned(&bytes, offset, 4, false);
}

export function readU32BE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readUnsigned(&bytes, offset, 4, true);
}

function appendUnsigned(value: i64, width: i32, bigEndian: bool, output: &mut ByteBuffer): bool {
    let bound: i64 = 65536;
    if (width == 4) { bound = 4294967296; }
    if (value < 0 || value >= bound || width > 1048576 - byteLength(output)) { return false; }
    let i = 0;
    let scale: i64 = 1;
    if (bigEndian) { scale = bound / 256; }
    while (i < width) {
        pushByte(output, ((value / scale) % 256) as i32);
        if (bigEndian) { scale = scale / 256; }
        else { scale = scale * 256; }
        i = i + 1;
    }
    return true;
}

export function appendU16LE(value: i64, output: &mut ByteBuffer): bool {
    return appendUnsigned(value, 2, false, &mut output);
}

export function appendU16BE(value: i64, output: &mut ByteBuffer): bool {
    return appendUnsigned(value, 2, true, &mut output);
}

export function appendU32LE(value: i64, output: &mut ByteBuffer): bool {
    return appendUnsigned(value, 4, false, &mut output);
}

export function appendU32BE(value: i64, output: &mut ByteBuffer): bool {
    return appendUnsigned(value, 4, true, &mut output);
}
