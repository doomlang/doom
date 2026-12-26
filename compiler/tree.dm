import { println } from "std/io";
import { argBytes, argCount, newBuffer, byteAt, byteLength } from "std/bytes";
import { openWrite, writeByte } from "std/fs";
import { parseModule } from "./frontend/parser.dm";
import { readSource } from "./frontend/source.dm";

function main(): i32 {
    if (argCount() != 2) {
        println("Usage: doom-tree INPUT TREE");
        return 1;
    }
    const input = argBytes(0);
    const output = argBytes(1);
    const source = newBuffer();
    if (!readSource(&input, &mut source)) {
        println("source exceeds 1 MiB");
        return 3;
    }
    const arena = newBuffer();
    if (parseModule(&source, &mut arena) < 0) { return 2; }

    const file = openWrite(output);
    const header = [68, 65, 83, 84, 1, 0, 0, 0];
    let index = 0;
    while (index < header.length) {
        writeByte(file, header[index]);
        index = index + 1;
    }
    index = 0;
    const length = byteLength(arena);
    while (index < length) {
        writeByte(file, byteAt(arena, index));
        index = index + 1;
    }
    return 0;
}
