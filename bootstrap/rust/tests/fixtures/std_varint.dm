import { byteAt, byteLength, newBuffer, pushByte, truncateBytes } from "std/bytes";
import { repeatByte } from "std/buffer";
import { appendULEB128, appendSLEB128, readULEB128, readSLEB128 } from "std/varint";

function signed(value: i64, size: i32, out: &mut ByteBuffer): bool {
    truncateBytes(out, 1);
    if (!appendSLEB128(value, &mut out) || byteLength(out) != size + 1) { return false; }
    const decoded = readSLEB128(&out, 1);
    return decoded.valid && decoded.value == value && decoded.next == size + 1;
}

function main(): i32 {
    const encoded = newBuffer();
    pushByte(encoded, 42);
    if (!appendULEB128(624485, &mut encoded) || byteLength(encoded) != 4) { return 1; }
    if (byteAt(encoded, 1) != 229 || byteAt(encoded, 2) != 142 || byteAt(encoded, 3) != 38) { return 2; }
    const unsigned = readULEB128(&encoded, 1);
    if (!unsigned.valid || unsigned.value != 624485 || unsigned.next != 4) { return 3; }
    if (!appendULEB128(9223372036854775807, &mut encoded)) { return 4; }
    const maximum = readULEB128(&encoded, unsigned.next);
    if (!maximum.valid || maximum.value != 9223372036854775807 || maximum.next != 13) { return 5; }
    if (appendULEB128(-1, &mut encoded) || byteLength(encoded) != 13) { return 6; }
    if (!signed(-624485, 3, &mut encoded) || byteAt(encoded, 1) != 155
        || byteAt(encoded, 2) != 241 || byteAt(encoded, 3) != 89) { return 7; }
    if (!signed(0, 1, &mut encoded) || !signed(63, 1, &mut encoded) || !signed(64, 2, &mut encoded)
        || !signed(-64, 1, &mut encoded) || !signed(-65, 2, &mut encoded)
        || !signed(-9223372036854775808, 10, &mut encoded) || !signed(9223372036854775807, 10, &mut encoded)) { return 8; }
    if (readULEB128(&encoded, 1).valid || readSLEB128(&encoded, -1).next != -1) { return 9; }

    truncateBytes(encoded, 1);
    pushByte(encoded, 128);
    const truncated = readULEB128(&encoded, 1);
    if (truncated.valid || truncated.next != 1 || readSLEB128(&encoded, 1).valid) { return 10; }
    pushByte(encoded, 0);
    if (readULEB128(&encoded, 1).valid || readSLEB128(&encoded, 1).valid) { return 11; }
    truncateBytes(encoded, 1);
    pushByte(encoded, 255);
    pushByte(encoded, 127);
    if (readSLEB128(&encoded, 1).valid) { return 12; }
    truncateBytes(encoded, 1);
    if (!repeatByte(128, 9, &mut encoded)) { return 13; }
    pushByte(encoded, 1);
    if (readSLEB128(&encoded, 1).valid || readULEB128(&encoded, 1).valid) { return 14; }

    truncateBytes(encoded, 1);
    if (!repeatByte(0, 1048574, &mut encoded)) { return 15; }
    if (appendULEB128(128, &mut encoded) || appendSLEB128(-65, &mut encoded)
        || byteLength(encoded) != 1048575 || byteAt(encoded, 0) != 42) { return 16; }
    if (!appendULEB128(1, &mut encoded) || byteLength(encoded) != 1048576) { return 17; }
    return 42;
}
