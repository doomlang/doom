import { argBytes, newBuffer, byteAt, byteLength } from "std/bytes";
import { openWrite, writeByte } from "std/fs";
import { parseModule } from "./frontend/parser.dm";
import { readSource } from "./frontend/source.dm";
import { analyzeConstant } from "./semantic/constant.dm";
import { encodeLocals } from "./backend/locals.dm";
import { encodeConstant } from "./backend/constant_bytecode.dm";

function main(): i32 {
    const input = argBytes(0);
    const output = argBytes(1);
    const source = newBuffer();
    readSource(&input, &mut source);
    const arena = newBuffer();
    if (parseModule(&source, &mut arena) < 0) { return 2; }
    const program = analyzeConstant(&source, &arena);
    const artifact = newBuffer();
    if (program.valid) {
        encodeConstant(program, &mut artifact);
    } else if (!encodeLocals(&source, &arena, &mut artifact)) {
        return 3;
    }
    const file = openWrite(output);
    let offset = 0;
    const length = byteLength(artifact);
    while (offset < length) {
        writeByte(file, byteAt(artifact, offset));
        offset = offset + 1;
    }
    return 0;
}
