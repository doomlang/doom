import { appendLiteral, argBytes, byteAt, byteLength, newBuffer, pushByte, truncateBytes } from "std/bytes";
import { bytesEqual } from "std/buffer";
import { appendComponent, basenameRange, directoryPrefixLength, extensionRange, parentRange } from "std/path";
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
    const sample = newBuffer();
    if (!appendLiteral(sample, "/a//b/")) { return 6; }
    const parent = parentRange(&sample);
    if (parent.begin != 0 || parent.end != 2 || directoryPrefixLength(&sample) != 6) { return 7; }
    truncateBytes(sample, 2);
    if (parentRange(&sample).end != 1 || directoryPrefixLength(&sample) != 1) { return 8; }
    truncateBytes(sample, 1);
    if (parentRange(&sample).end != 1 || directoryPrefixLength(&sample) != 1) { return 9; }
    truncateBytes(sample, 0);
    if (parentRange(&sample).end != 0 || directoryPrefixLength(&sample) != 0) { return 10; }
    if (!appendLiteral(sample, "leaf") || parentRange(&sample).end != 0
        || directoryPrefixLength(&sample) != 0) { return 11; }
    writeNew(&path, &copy);
    return 42;
}
