import { println } from "std/io";
import { argBytes, argCount, newBuffer, byteAt, byteLength } from "std/bytes";
import { openWrite, writeByte } from "std/fs";
import { syntaxArenaLimit } from "./frontend/arena.dm";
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
    const read = readSource(&input, &mut source);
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

    if (position < 0) { return 2; }

    const file = openWrite(output);
    writeByte(file, 68); // D
    writeByte(file, 65); // A
    writeByte(file, 83); // S
    writeByte(file, 84); // T
    writeByte(file, 1);  // Format version, little-endian u32.
    writeByte(file, 0);
    writeByte(file, 0);
    writeByte(file, 0);
    let index = 0;
    const length = byteLength(arena);
    while (index < length) {
        writeByte(file, byteAt(arena, index));
        index = index + 1;
    }
    return 0;
}
