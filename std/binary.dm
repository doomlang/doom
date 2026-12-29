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

// Interpret the high word as signed before widening and combining it.
function readI64(bytes: &ByteBuffer, offset: i32, bigEndian: bool): BinaryWord {
    if (offset < 0 || offset > byteLength(bytes) - 8) {
        return BinaryWord { valid: false, value: 0 };
    }
    const first = readUnsigned(&bytes, offset, 4, bigEndian);
    const second = readUnsigned(&bytes, offset + 4, 4, bigEndian);
    let high = second.value;
    let low = first.value;
    if (bigEndian) { high = first.value; low = second.value; }
    if (high >= 2147483648) { high = high - 4294967296; }
    return BinaryWord { valid: true, value: high * 4294967296 + low };
}

export function readI64LE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readI64(&bytes, offset, false);
}

export function readI64BE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readI64(&bytes, offset, true);
}

function appendI64(value: i64, bigEndian: bool, output: &mut ByteBuffer): bool {
    if (8 > 1048576 - byteLength(output)) { return false; }
    let low = value % 4294967296;
    let high = value / 4294967296;
    if (low < 0) { low = low + 4294967296; high = high - 1; }
    if (high < 0) { high = high + 4294967296; }
    if (bigEndian) {
        return appendU32BE(high, &mut output) && appendU32BE(low, &mut output);
    }
    return appendU32LE(low, &mut output) && appendU32LE(high, &mut output);
}

export function appendI64LE(value: i64, output: &mut ByteBuffer): bool {
    return appendI64(value, false, &mut output);
}

export function appendI64BE(value: i64, output: &mut ByteBuffer): bool {
    return appendI64(value, true, &mut output);
}

function readSigned(bytes: &ByteBuffer, offset: i32, width: i32, bigEndian: bool): BinaryWord {
    const word = readUnsigned(&bytes, offset, width, bigEndian);
    if (!word.valid) { return word; }
    let modulus: i64 = 65536;
    if (width == 4) { modulus = 4294967296; }
    if (word.value >= modulus / 2) {
        return BinaryWord { valid: true, value: word.value - modulus };
    }
    return word;
}

export function readI16LE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readSigned(&bytes, offset, 2, false);
}

export function readI16BE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readSigned(&bytes, offset, 2, true);
}

export function readI32LE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readSigned(&bytes, offset, 4, false);
}

export function readI32BE(bytes: &ByteBuffer, offset: i32): BinaryWord {
    return readSigned(&bytes, offset, 4, true);
}

function appendSigned(value: i32, width: i32, bigEndian: bool, output: &mut ByteBuffer): bool {
    if (width == 2 && (value < -32768 || value > 32767)) { return false; }
    let bits = value as i64;
    if (bits < 0) {
        if (width == 2) { bits = bits + 65536; }
        else { bits = bits + 4294967296; }
    }
    return appendUnsigned(bits, width, bigEndian, &mut output);
}

export function appendI16LE(value: i32, output: &mut ByteBuffer): bool {
    return appendSigned(value, 2, false, &mut output);
}

export function appendI16BE(value: i32, output: &mut ByteBuffer): bool {
    return appendSigned(value, 2, true, &mut output);
}

export function appendI32LE(value: i32, output: &mut ByteBuffer): bool {
    return appendSigned(value, 4, false, &mut output);
}

export function appendI32BE(value: i32, output: &mut ByteBuffer): bool {
    return appendSigned(value, 4, true, &mut output);
}
