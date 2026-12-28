import { argBytes, byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { bytesEqual, repeatByte } from "std/buffer";
import { appendBase64, decodeBase64 } from "std/base64";
import { printBytes } from "std/io";

function main(): i32 {
    const mode = argBytes(0);
    const input = argBytes(1);
    const output = newBuffer();
    const first = byteAt(mode, 0);
    if (first == 101) {
        if (!appendBase64(&input, &mut output)) { return 1; }
    } else if (first == 100) {
        pushByte(output, 33);
        if (!decodeBase64(&input, &mut output)) {
            printBytes(output);
            return 2;
        }
    } else if (first == 98) {
        const original = newBuffer();
        let byte = 0;
        while (byte < 256) { pushByte(original, byte); byte = byte + 1; }
        const encoded = newBuffer();
        if (!appendBase64(&original, &mut encoded) || byteLength(encoded) != 344
            || !decodeBase64(&encoded, &mut output) || !bytesEqual(&original, &output)) { return 3; }
        return 0;
    } else {
        const size = 1048573;
        if (!repeatByte(33, size, &mut output) || appendBase64(&input, &mut output)
            || decodeBase64(&input, &mut output) || byteLength(output) != size
            || byteAt(output, size - 1) != 33) { return 4; }
        return 0;
    }
    printBytes(output);
    return 0;
}
