import { byteAt, byteLength, newBuffer } from "std/bytes";
import { appendI64BE, appendI64LE, readI64BE, readI64LE, readU16LE, readU16BE, readU32LE, readU32BE, appendU16LE, appendU16BE, appendU32LE, appendU32BE } from "std/binary";

function main(): i32 {
    const bytes = newBuffer();
    if (!appendU16LE(258, &mut bytes) || !appendU16BE(258, &mut bytes) ||
        !appendU32LE(2147483650, &mut bytes) || !appendU32BE(4294967295, &mut bytes)) { return 1; }
    if (byteAt(bytes, 0) != 2 || byteAt(bytes, 2) != 1 || byteAt(bytes, 4) != 2 ||
        byteAt(bytes, 7) != 128 || byteAt(bytes, 8) != 255) { return 2; }
    const low = readU16LE(&bytes, 0);
    const high = readU16BE(&bytes, 2);
    const wide = readU32LE(&bytes, 4);
    if (!low.valid || low.value != 258 || !high.valid || high.value != 258 ||
        !wide.valid || wide.value != 2147483650 || readU32BE(&bytes, 8).value != 4294967295) { return 3; }
    if (readU32BE(&bytes, 9).valid || readU16LE(&bytes, -1).valid ||
        appendU32LE(-1, &mut bytes) || appendU32BE(4294967296, &mut bytes) ||
        appendU16BE(65536, &mut bytes) || byteLength(bytes) != 12) { return 4; }
    if (!appendI64LE(-9223372036854775808, &mut bytes)
        || !appendI64BE(9223372036854775807, &mut bytes)
        || !appendI64LE(-4294967297, &mut bytes)
        || !appendI64BE(-1, &mut bytes)) { return 5; }
    if (byteAt(bytes, 19) != 128 || byteAt(bytes, 20) != 127 || byteAt(bytes, 28) != 255
        || byteAt(bytes, 32) != 254 || byteLength(bytes) != 44) { return 6; }
    if (readI64LE(&bytes, 12).value != -9223372036854775808
        || readI64BE(&bytes, 20).value != 9223372036854775807
        || readI64LE(&bytes, 28).value != -4294967297
        || readI64BE(&bytes, 36).value != -1) { return 7; }
    if (readI64LE(&bytes, -1).valid || readI64BE(&bytes, 37).valid) { return 8; }
    return 42;
}
