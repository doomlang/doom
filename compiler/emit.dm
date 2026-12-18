import { argBytes, newBuffer, byteAt, byteLength } from "std/bytes";
import { openWrite, writeByte } from "std/fs";
import { loadProject, moduleCount } from "./frontend/modules.dm";
import { analyzeConstant } from "./semantic/constant.dm";
import { encodeLocals } from "./backend/locals.dm";
import { encodeConstant } from "./backend/constant_bytecode.dm";

function main(): i32 {
    const input = argBytes(0);
    const output = argBytes(1);
    const source = newBuffer();
    const arena = newBuffer();
    const modules = newBuffer();
    const edges = newBuffer();
    const loaded = loadProject(&input, &mut source, &mut arena, &mut modules, &mut edges);
    if (loaded < 0) { return -loaded; }
    const artifact = newBuffer();
    let constant = false;
    if (moduleCount(&modules) == 1) {
        const program = analyzeConstant(&source, &arena);
        if (program.valid) {
            encodeConstant(program, &mut artifact);
            constant = true;
        }
    }
    if (!constant && !encodeLocals(&source, &arena, &modules, &edges, &mut artifact)) { return 3; }
    const file = openWrite(output);
    let offset = 0;
    const length = byteLength(artifact);
    while (offset < length) {
        writeByte(file, byteAt(artifact, offset));
        offset = offset + 1;
    }
    return 0;
}
