import { println } from "std/io";
import { argBytes, argCount, newBuffer } from "std/bytes";
import { openWrite, writeByte } from "std/fs";
import { syntaxArenaLimit } from "./frontend/arena.dm";
import { parseModule } from "./frontend/parser.dm";
import { readSource } from "./frontend/source.dm";

function main(): i32 {
    if (argCount() != 2) {
        println("Usage: doom-syntax INPUT REPORT");
        return 1;
    }
    const path = argBytes(0);
    const source = newBuffer();
    const read = readSource(&path, &mut source);
    if (read != 0) {
        if (read == 5) { println("source exceeds 1 MiB"); }
        else { println("could not read source"); }
        return 3;
    }
    const arena = newBuffer();
    const position = parseModule(&source, &mut arena);
    if (syntaxArenaLimit(position)) {
        println("syntax tree exceeds the 1 MiB bootstrap arena");
        return 3;
    }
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
