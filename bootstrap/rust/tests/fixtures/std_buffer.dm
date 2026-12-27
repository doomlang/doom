import { bytesEqual, startsWithBytes, endsWithBytes, findByte, lastByteIndex, appendRange, appendBytes, repeatByte } from "std/buffer";
import { newBuffer, pushByte, byteLength } from "std/bytes";

function main(): i32 {
    const source = newBuffer();
    if (!repeatByte(65, 2, &mut source)) { return 1; }
    pushByte(source, 66);
    const prefix = newBuffer();
    if (!appendRange(&source, 0, 2, &mut prefix)) { return 2; }
    if (!startsWithBytes(&source, &prefix) || endsWithBytes(&source, &prefix)) { return 3; }
    if (findByte(&source, 66, 0) != 2 || lastByteIndex(&source, 65) != 1) { return 4; }
    if (appendRange(&source, 0, 4, &mut prefix) || byteLength(prefix) != 2) { return 5; }
    const copy = newBuffer();
    if (!appendBytes(&source, &mut copy) || !bytesEqual(&source, &copy)) { return 6; }
    return 42;
}
