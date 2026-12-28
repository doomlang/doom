import { appendLiteral, byteAt, newBuffer, setI32LE } from "std/bytes";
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

function markTargets(input: &ByteBuffer, fn: CFunction, marks: &mut ByteBuffer): bool {
    if (!repeatByte(0, fn.instructions * 4, &mut marks)) { return false; }
    let pos = fn.code;
    let i = 0;
    while (i < fn.instructions) {
        const op = byteAt(input, pos + 12);
        if (op == 6 || op == 7) {
            let at = pos + 13;
            if (op == 6) { at = pos + 18; }
            const target = linkWord(&input, at);
            if (target < 0 || target >= fn.instructions) { return false; }
            setI32LE(marks, target * 4, 1);
        }
        pos = instructionEnd(&input, pos + 12);
        i = i + 1;
    }
    return true;
}

function body(input: &ByteBuffer, table: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction, external: bool): bool {
    const marks = newBuffer();
    if (!markTargets(&input, fn, &mut marks) || !signature(&input, &mut out, id, fn, external)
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
    let pos = fn.code;
    i = 0;
    while (i < fn.instructions) {
        if (linkWord(&marks, i * 4) == 1) {
            if (!labelName(&mut out, i) || !appendLiteral(out, ":") || !endLine(&mut out)) { return false; }
        }
        if (!appendLiteral(out, "    ") || !emitInstruction(&input, pos + 12, id, fn, &table, &mut out)
            || !endLine(&mut out)) { return false; }
        pos = instructionEnd(&input, pos + 12);
        i = i + 1;
    }
    return appendLiteral(out, "    __builtin_trap();") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

export function emitC11(input: &ByteBuffer, out: &mut ByteBuffer): bool {
    const table = newBuffer();
    const entry = indexLinkIr(&input, &mut table);
    if (entry < -1) { return false; }
    const runtime = linkWord(&table, 0) == 1;
    if (!preamble(&mut out, runtime) || !simdPreamble(&mut out)
        || (runtime && !filePreamble(&mut out))) { return false; }
    const count = functionRows(&table);
    let i = 0;
    while (i < count) {
        const fn = functionRow(&table, i);
        const external = fn.abi != 0 && i != entry;
        if (fn.results > 1) {
            if (!resultType(&mut out, i) || !appendLiteral(out, " { int64_t v[")
                || !appendI32(fn.results, &mut out) || !appendLiteral(out, "]; };") || !endLine(&mut out)) {
                return false;
            }
        }
        if (!allowedSymbol(&input, fn, runtime) || !signature(&input, &mut out, i, fn, external)) { return false; }
        if (external) {
            if (!appendLiteral(out, " __asm__(DM_SYMBOL ") || !repeatByte(34, 1, &mut out)
                || !appendRange(&input, fn.name, fn.name + fn.nameLength, &mut out)
                || !repeatByte(34, 1, &mut out) || !appendLiteral(out, ")")) { return false; }
        }
        if (!appendLiteral(out, ";") || !endLine(&mut out)) { return false; }
        i = i + 1;
    }
    i = 0;
    while (i < count) {
        const fn = functionRow(&table, i);
        if (fn.abi != 1 && !body(&input, &table, &mut out, i, fn, fn.abi == 2 && i != entry)) { return false; }
        i = i + 1;
    }
    if (entry == -1) { return true; }
    if (runtime) {
        if (!appendLiteral(out, "int main(int argc, char **argv) { doom_m5_set_args(argc, argv); ")) { return false; }
    } else if (!appendLiteral(out, "int main(void) { ")) { return false; }
    return appendLiteral(out, "return (int)") && functionName(&mut out, entry) && appendLiteral(out, "(); }") && endLine(&mut out);
}
