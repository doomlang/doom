import { argBytes, byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { tryReadFile, tryWriteFile, tryCanonicalPath } from "std/fs";
import { readFile, writeFileNew } from "std/files";

function main(): i32 {
    const source = argBytes(0);
    const missing = argBytes(1);
    const destination = argBytes(2);
    const oversized = argBytes(3);
    const invalid = newBuffer();
    const output = newBuffer();
    pushByte(output, 58);

    const canonical = newBuffer();
    if (tryCanonicalPath(missing, canonical) != 1 || byteLength(canonical) != 0) { return 12; }
    if (tryCanonicalPath(source, canonical) != 0 || byteAt(canonical, 0) != 47) { return 13; }
    if (tryReadFile(missing, 10, output) != 1) { return 1; }
    if (tryReadFile(source, 2, output) != 5) { return 2; }
    if (tryReadFile(oversized, 8192, output) != 5 || byteLength(output) != 1) { return 11; }
    if (tryReadFile(source, -1, output) != 4) { return 3; }
    if (tryReadFile(source, 1048576, output) != 4) { return 4; }
    if (tryReadFile(invalid, 10, output) != 4) { return 5; }
    pushByte(invalid, 0);
    if (tryWriteFile(invalid, output) != 4 || byteLength(output) != 1) { return 6; }

    const read = readFile(&canonical, 4, &mut output);
    if (read.status != 0 || read.appended != 4 || byteLength(output) != 5) { return 7; }
    if (byteAt(output, 0) != 58 || byteAt(output, 1) != 0 || byteAt(output, 4) != 255) { return 8; }
    if (writeFileNew(&destination, &output) != 0) { return 9; }
    if (tryWriteFile(destination, source) != 2) { return 10; }
    return 42;
}
