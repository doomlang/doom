import { argBytes, byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { bytesEqual } from "std/buffer";
import { appendHex, decodeHex } from "std/hex";

function main(): i32 {
    const input = argBytes(0);
    const expected = argBytes(1);
    const invalid = argBytes(2);
    const odd = argBytes(3);
    const output = newBuffer();
    if (!decodeHex(&input, &mut output)) { return 1; }
    if (byteLength(output) != 3 || byteAt(output, 0) != 0 || byteAt(output, 1) != 127 || byteAt(output, 2) != 255) {
        return 2;
    }
    if (decodeHex(&invalid, &mut output) || decodeHex(&odd, &mut output)) { return 3; }
    const encoded = newBuffer();
    pushByte(encoded, 58);
    if (!appendHex(&output, &mut encoded) || !bytesEqual(&encoded, &expected)) { return 4; }
    return 42;
}
