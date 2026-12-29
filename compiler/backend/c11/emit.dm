import { appendLiteral, byteAt, byteLength, newBuffer, setI32LE, truncateBytes } from "std/bytes";
import { printBytes, println } from "std/io";
import { tryOpenWrite, streamStatus, tryWriteChunk } from "std/fs";
import { appendRange, repeatByte } from "std/buffer";
import { appendI32 } from "std/num";
import { CFunction, functionRow, functionRows, indexLinkIr, instructionEnd, linkWord } from "./layout.dm";
import { endLine, functionName, labelName, preamble, resultType } from "./text.dm";
import { emitInstruction } from "./instructions.dm";
import { filePreamble } from "./files.dm";
import { simdPreamble } from "./simd.dm";
import { allowedSymbol, scalarType } from "./linkage.dm";
import { internalType, operand, pointerTag } from "./registers.dm";

function signature(input: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction, external: bool): bool {
    if (!external && !appendLiteral(out, "static __attribute__((unused)) ")) { return false; }
    if (fn.results > 1) {
        if (!resultType(&mut out, id)) { return false; }
    } else if (fn.abi == 0) {
        if (!appendLiteral(out, "int64_t")) { return false; }
    } else if (!scalarType(&mut out, fn.result)) { return false; }
    if (!appendLiteral(out, " ") || !functionName(&mut out, id) || !appendLiteral(out, "(")) { return false; }
    if (fn.parameters == 0 && !appendLiteral(out, "void")) { return false; }
    let i = 0;
    while (i < fn.parameters) {
        if (i > 0 && !appendLiteral(out, ", ")) { return false; }
        if (fn.abi == 0) {
            if (!internalType(&mut out, byteAt(input, fn.types + i))) { return false; }
        } else if (!scalarType(&mut out, byteAt(input, fn.types + i))) { return false; }
        if (!appendLiteral(out, " a") || !appendI32(i, &mut out)) { return false; }
        i = i + 1;
    }
    return appendLiteral(out, ")");
}

// Each word holds an opcode byte offset and a low bit marking a jump target.
function indexBody(input: &ByteBuffer, fn: CFunction, rows: &mut ByteBuffer): bool {
    if (!repeatByte(0, fn.instructions * 4, &mut rows)) { return false; }
    let pos = fn.code;
    let i = 0;
    while (i < fn.instructions) {
        const opcode = pos + 12;
        const row = i * 4;
        setI32LE(rows, row, opcode * 2 + linkWord(&rows, row) % 2);
        const op = byteAt(input, opcode);
        if (op == 6 || op == 7) {
            let at = opcode + 1;
            if (op == 6) { at = opcode + 6; }
            const target = linkWord(&input, at);
            if (target < 0 || target >= fn.instructions) { return false; }
            const targetRow = target * 4;
            const current = linkWord(&rows, targetRow);
            setI32LE(rows, targetRow, current - current % 2 + 1);
        }
        pos = instructionEnd(&input, opcode);
        if (pos < 0) { return false; }
        i = i + 1;
    }
    return true;
}

function body(input: &ByteBuffer, table: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction, external: bool): bool {
    const rows = newBuffer();
    if (!indexBody(&input, fn, &mut rows) || !signature(&input, &mut out, id, fn, external)
        || !appendLiteral(out, " {") || !endLine(&mut out)) { return false; }
    if (fn.registers > 0) {
        if (!appendLiteral(out, "    int64_t r[") || !appendI32(fn.registers, &mut out)
            || !appendLiteral(out, "] = {0}; (void)r;") || !endLine(&mut out)) { return false; }
    }
    let i = 0;
    while (i < fn.registers) {
        const tag = byteAt(input, fn.types + i);
        if (pointerTag(tag)) {
            if (!appendLiteral(out, "    ") || !internalType(&mut out, tag)
                || !appendLiteral(out, " ") || !operand(&input, &mut out, fn, i)
                || !appendLiteral(out, " = NULL; (void)") || !operand(&input, &mut out, fn, i)
                || !appendLiteral(out, ";") || !endLine(&mut out)) { return false; }
        }
        i = i + 1;
    }
    i = 0;
    while (i < fn.parameters) {
        if (!appendLiteral(out, "    ") || !operand(&input, &mut out, fn, i) || !appendLiteral(out, " = a")
            || !appendI32(i, &mut out) || !appendLiteral(out, ";") || !endLine(&mut out)) { return false; }
        i = i + 1;
    }
    i = 0;
    while (i < fn.instructions) {
        const row = linkWord(&rows, i * 4);
        if (row % 2 == 1) {
            if (!labelName(&mut out, i) || !appendLiteral(out, ":") || !endLine(&mut out)) { return false; }
        }
        if (!appendLiteral(out, "    ") || !emitInstruction(&input, row / 2, id, fn, &table, &mut out)
            || !endLine(&mut out)) { return false; }
        i = i + 1;
    }
    return appendLiteral(out, "    __builtin_trap();") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

function declaration(input: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction,
                     external: bool): bool {
    if (fn.results > 1) {
        if (!resultType(&mut out, id) || !appendLiteral(out, " { int64_t v[")
            || !appendI32(fn.results, &mut out) || !appendLiteral(out, "]; };") || !endLine(&mut out)) {
            return false;
        }
    }
    if (!signature(&input, &mut out, id, fn, external)) { return false; }
    if (external) {
        if (!appendLiteral(out, " __asm__(DM_SYMBOL ") || !repeatByte(34, 1, &mut out)
            || !appendRange(&input, fn.name, fn.name + fn.nameLength, &mut out)
            || !repeatByte(34, 1, &mut out) || !appendLiteral(out, ")")) { return false; }
    }
    return appendLiteral(out, ";") && endLine(&mut out);
}

function section(input: &ByteBuffer, table: &ByteBuffer, entry: i32, index: i32, out: &mut ByteBuffer): bool {
    const runtime = linkWord(&table, 0) == 1;
    const count = functionRows(&table);
    if (index == -1) {
        return preamble(&mut out, runtime) && simdPreamble(&mut out)
            && (!runtime || filePreamble(&mut out));
    }
    if (index < count) {
        const fn = functionRow(&table, index);
        return declaration(&input, &mut out, index, fn, fn.abi != 0 && index != entry);
    }
    if (index < count * 2) {
        const id = index - count;
        const fn = functionRow(&table, id);
        return fn.abi == 1 || body(&input, &table, &mut out, id, fn, fn.abi == 2 && id != entry);
    }
    if (entry == -1) { return true; }
    if (runtime) {
        if (!appendLiteral(out, "int main(int argc, char **argv) { doom_m5_set_args(argc, argv); ")) { return false; }
    } else if (!appendLiteral(out, "int main(void) { ")) { return false; }
    return appendLiteral(out, "return (int)") && functionName(&mut out, entry)
        && appendLiteral(out, "(); }") && endLine(&mut out);
}

function reportSection(input: &ByteBuffer, table: &ByteBuffer, index: i32, out: &mut ByteBuffer): i32 {
    truncateBytes(out, 0);
    if (!appendLiteral(out, "doomc: C11 could not emit ")) { return -1; }
    const count = functionRows(&table);
    if (index == -1) {
        if (!appendLiteral(out, "the preamble")) { return -1; }
    } else if (index == count * 2) {
        if (!appendLiteral(out, "the entry wrapper")) { return -1; }
    } else {
        let id = index;
        if (index < count) {
            if (!appendLiteral(out, "the declaration of ")) { return -1; }
        } else {
            id = index - count;
            if (!appendLiteral(out, "the body of ")) { return -1; }
        }
        const fn = functionRow(&table, id);
        if (!appendRange(&input, fn.name, fn.name + fn.nameLength, &mut out)) { return -1; }
    }
    if (!appendLiteral(out, " within supported operations and the 1 MiB section limit")) { return -1; }
    printBytes(out);
    println("");
    return -2;
}

// Preflight every section before creating the destination. Each section
// fits in one buffer, while the translation unit can be larger.
export function writeC11(input: &ByteBuffer, path: &ByteBuffer): i32 {
    const table = newBuffer();
    const entry = indexLinkIr(&input, &mut table);
    if (entry < -1) { return -1; }
    const count = functionRows(&table);
    const last = count * 2;
    const runtime = linkWord(&table, 0) == 1;
    const chunk = newBuffer();
    let index = 0;
    while (index < count) {
        const fn = functionRow(&table, index);
        if (!allowedSymbol(&input, fn, runtime)) {
            if (!appendLiteral(chunk, "doomc: C11 symbol conflicts with the generated program or runtime: ")
                || !appendRange(&input, fn.name, fn.name + fn.nameLength, &mut chunk)) { return -1; }
            printBytes(chunk);
            println("");
            return -2;
        }
        index = index + 1;
    }
    index = -1;
    while (index <= last) {
        if (!section(&input, &table, entry, index, &mut chunk)) {
            return reportSection(&input, &table, index, &mut chunk);
        }
        truncateBytes(chunk, 0);
        index = index + 1;
    }

    const file = tryOpenWrite(path);
    const status = streamStatus(file);
    if (status != 0) { return status; }
    index = -1;
    while (index <= last) {
        if (!section(&input, &table, entry, index, &mut chunk)) { return 6; }
        const length = byteLength(chunk);
        let offset = 0;
        while (offset < length) {
            const written = tryWriteChunk(file, chunk, offset, length);
            if (written < 0) { return -written; }
            if (written == 0) { return 6; }
            offset = offset + written;
        }
        truncateBytes(chunk, 0);
        index = index + 1;
    }
    return 0;
}
