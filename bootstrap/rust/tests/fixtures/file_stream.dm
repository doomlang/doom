import { argBytes, byteAt, byteLength, newBuffer, pushByte, truncateBytes } from "std/bytes";
import { tryOpenRead, tryOpenWrite, streamStatus, tryReadChunk, tryWriteChunk } from "std/fs";

function main(): i32 {
    const source = argBytes(0);
    const target = argBytes(1);
    const absent = argBytes(2);
    const buffer = newBuffer();
    const missing = tryOpenRead(absent);
    if (streamStatus(missing) != 1 || tryReadChunk(missing, 1, buffer) != -1) { return 1; }
    const invalid = tryOpenRead(buffer);
    if (streamStatus(invalid) != 4) { return 2; }

    const input = tryOpenRead(source);
    if (streamStatus(input) != 0) { return 3; }
    const opened = tryOpenWrite(target);
    const output = opened;
    if (streamStatus(output) != 0) { return 4; }
    const duplicate = tryOpenWrite(target);
    if (streamStatus(duplicate) != 2 || tryWriteChunk(duplicate, buffer, 0, 1) != -2) { return 5; }

    pushByte(buffer, 42);
    if (tryReadChunk(input, 0, buffer) != -4 || tryReadChunk(input, 1048576, buffer) != -4) { return 6; }
    if (tryReadChunk(output, 1, buffer) != -6 || byteLength(buffer) != 1 || byteAt(buffer, 0) != 42) { return 7; }
    if (tryWriteChunk(input, buffer, 0, 1) != -6) { return 8; }
    if (tryWriteChunk(output, buffer, -1, 1) != -4 || tryWriteChunk(output, buffer, 0, 2) != -4) { return 9; }
    truncateBytes(buffer, 0);
    while (true) {
        const count = tryReadChunk(input, 8192, buffer);
        if (count < 0 || count != byteLength(buffer)) { return 10; }
        if (count == 0) { return 42; }
        let offset = 0;
        while (offset < count) {
            const written = tryWriteChunk(output, buffer, offset, count);
            if (written <= 0) { return 11; }
            offset = offset + written;
        }
        truncateBytes(buffer, 0);
    }
    return 12;
}
