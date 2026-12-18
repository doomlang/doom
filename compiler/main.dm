import { argBytes, newBuffer, pushByte } from "std/bytes";
import { openRead, readByte, openWrite, writeByte } from "std/fs";
import { parseModule } from "./frontend/parser.dm";

function main(): i32 {
    const path = argBytes(0);
    const input = openRead(path);
    const source = newBuffer();
    let byte = readByte(input);
    while (byte != -1) {
        pushByte(source, byte);
        byte = readByte(input);
    }
    const position = parseModule(&source);
    const reportPath = argBytes(1);
    const report = openWrite(reportPath);
    // Signed little-endian i32: end offset on success, -(error offset + 1) on error.
    let encoded = position as i64;
    if (position < 0) { encoded = encoded + 4294967296; }
    let index = 0;
    while (index < 4) {
        writeByte(report, (encoded % 256) as i32);
        encoded = encoded / 256;
        index = index + 1;
    }
    if (position < 0) { return 2; }
    return 0;
}
