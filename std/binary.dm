// Fixed-width and variable-length integers in byte buffers.
import { truncate } from "./core/intrinsics.dm";

// Appends values to a byte vector.
export struct ByteWriter {
    bytes: Vector<u8>;

    function new(): ByteWriter {
        return ByteWriter { bytes: Vector.new() };
    }

    function littleEndian<T extends Integer>(self: &mut ByteWriter, value: T): void {
        for (const i of 0..sizeOf<T>() as u32) { self.bytes.push(truncate<u8, u64>(truncate<u64, T>(value) >> (i * 8))); }
    }

    function bigEndian<T extends Integer>(self: &mut ByteWriter, value: T): void {
        const size = sizeOf<T>() as u32;
        for (const i of 1..size + 1) { self.bytes.push(truncate<u8, u64>(truncate<u64, T>(value) >> ((size - i) * 8))); }
    }

    // Seven bits per byte, lowest first (LEB128).
    function varint(self: &mut ByteWriter, value: u64): void {
        let rest = value;
        while (rest >= 128) {
            self.bytes.push((rest & 127 | 128) as u8);
            rest >>= 7;
        }
        self.bytes.push(rest as u8);
    }

    // Signed numbers alternate, so small magnitudes stay short.
    function signedVarint(self: &mut ByteWriter, value: i64): void {
        const shifted = truncate<u64, i64>(value) << 1;
        self.varint(value < 0 ? ~shifted : shifted);
    }

    function append(self: &mut ByteWriter, bytes: []u8): void {
        self.bytes.append(bytes);
    }
}

// Reads values from a byte slice. Every method returns null, without
// advancing, when the input is too short or malformed.
export struct ByteReader {
    private bytes: []u8;
    readonly offset: usize;

    function new(bytes: []u8): ByteReader {
        return ByteReader { bytes: bytes, offset: 0 };
    }

    function remaining(self: &ByteReader): usize {
        return self.bytes.length - self.offset;
    }

    function take(self: &mut ByteReader, count: usize): []u8 | null {
        if (count > self.remaining()) { return null; }
        const start = self.offset;
        self.offset += count;
        return self.bytes[start..start + count];
    }

    function littleEndian<T extends Integer>(self: &mut ByteReader): T | null {
        const bytes = self.take(sizeOf<T>());
        if (bytes == null) { return null; }
        let value: u64 = 0;
        for (const i of 0..bytes.length) { value |= (bytes[i] as u64) << (i * 8); }
        return truncate<T, u64>(value);
    }

    function bigEndian<T extends Integer>(self: &mut ByteReader): T | null {
        const bytes = self.take(sizeOf<T>());
        if (bytes == null) { return null; }
        let value: u64 = 0;
        for (const byte of bytes) { value = (value << 8) | *byte as u64; }
        return truncate<T, u64>(value);
    }

    function varint(self: &mut ByteReader): u64 | null {
        let value: u64 = 0;
        for (const i of 0..10 as usize) {
            const byte = self.bytes.get(self.offset + i);
            if (byte == null) { return null; }
            const part = (*byte & 127) as u64;
            if (i == 9 && *byte > 1) { return null; }
            value |= part << (i * 7);
            if (*byte < 128) {
                self.offset += i + 1;
                return value;
            }
        }
        return null;
    }

    function signedVarint(self: &mut ByteReader): i64 | null {
        const value = self.varint();
        if (value == null) { return null; }
        const half = value >> 1;
        return truncate<i64, u64>((value & 1) == 1 ? ~half : half);
    }
}
