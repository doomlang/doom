import { argBytes, byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { bytesEqual } from "std/buffer";
import { appendComponent, basenameRange, extensionRange } from "std/path";
import { readBounded, writeNew } from "std/files";

function main(): i32 {
    const expected = argBytes(0);
    const input = argBytes(1);
    const output = argBytes(2);

    const data = newBuffer();
    pushByte(data, 65);
    if (readBounded(&input, 2, &mut data) || byteLength(data) != 1 || byteAt(data, 0) != 65) { return 1; }
    const copy = newBuffer();
    if (!readBounded(&input, byteLength(expected), &mut copy) || !bytesEqual(&copy, &expected)) { return 2; }

    const path = newBuffer();
    if (!appendComponent(&output, &mut path)) { return 3; }
    const base = basenameRange(&path);
    const extension = extensionRange(&path);
    if (base.begin != 0 || base.end != byteLength(path) || extension.end - extension.begin != 3) { return 4; }
    if (appendComponent(&input, &mut path)) { return 5; } // input contains a slash
    writeNew(&path, &copy);
    return 42;
}
