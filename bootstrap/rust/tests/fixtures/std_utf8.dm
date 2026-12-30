import { argBytes, byteLength, newBuffer, pushByte } from "std/bytes";
import { bytesEqual } from "std/buffer";
import { appendScalar, firstInvalidOffset, nextScalar, validUtf8Bytes } from "std/utf8";

function main(): i32 {
    const expected = argBytes(0);
    const output = newBuffer();
    if (!validUtf8Bytes(&output) || nextScalar(&output, 0).valid) { return 1; }
    if (!appendScalar(65, &mut output) || !appendScalar(233, &mut output) ||
        !appendScalar(8364, &mut output) || !appendScalar(128512, &mut output)) { return 2; }
    if (!bytesEqual(&output, &expected) || !validUtf8Bytes(&output)) { return 3; }
    const e = nextScalar(&output, 1);
    const euro = nextScalar(&output, e.next);
    const face = nextScalar(&output, euro.next);
    if (!e.valid || e.value != 233 || !euro.valid || euro.value != 8364 ||
        !face.valid || face.value != 128512 || face.next != byteLength(output)) { return 4; }
    if (appendScalar(-1, &mut output) || appendScalar(55296, &mut output) ||
        appendScalar(1114112, &mut output) || !bytesEqual(&output, &expected)) { return 5; }

    const overlong = newBuffer();
    pushByte(overlong, 224);
    pushByte(overlong, 128);
    pushByte(overlong, 128);
    const surrogate = newBuffer();
    pushByte(surrogate, 237);
    pushByte(surrogate, 160);
    pushByte(surrogate, 128);
    const aboveLimit = newBuffer();
    pushByte(aboveLimit, 244);
    pushByte(aboveLimit, 144);
    pushByte(aboveLimit, 128);
    pushByte(aboveLimit, 128);
    const truncated = newBuffer();
    pushByte(truncated, 240);
    pushByte(truncated, 159);
    if (validUtf8Bytes(&overlong) || validUtf8Bytes(&surrogate) ||
        validUtf8Bytes(&aboveLimit) || validUtf8Bytes(&truncated) ||
        nextScalar(&output, 2).valid || nextScalar(&output, -1).valid) { return 6; }
    if (firstInvalidOffset(&output) != -1 || firstInvalidOffset(&truncated) != 0) { return 7; }
    const tail = byteLength(output);
    pushByte(output, 0);
    pushByte(output, 194);
    pushByte(output, 65);
    if (firstInvalidOffset(&output) != tail + 1) { return 8; }
    return 42;
}
