import { appendLiteral, byteAt, byteLength, newBuffer, setI32LE } from "std/bytes";
import { repeatByte } from "std/buffer";
import { appendI32 } from "std/num";
import { CFunction, functionRow, indexLinkIr, instructionEnd, linkWord } from "./layout.dm";
import { endLine, functionName, labelName, preamble, registerName } from "./text.dm";
import { emitInstruction } from "./instructions.dm";

function signature(out: &mut ByteBuffer, id: i32, fn: CFunction): bool {
    if (!appendLiteral(out, "static __attribute__((unused)) int64_t ") || !functionName(&mut out, id)
        || !appendLiteral(out, "(")) { return false; }
    if (fn.parameters == 0 && !appendLiteral(out, "void")) { return false; }
    let i = 0;
    while (i < fn.parameters) {
        if ((i > 0 && !appendLiteral(out, ", ")) || !appendLiteral(out, "int64_t a")
            || !appendI32(i, &mut out)) { return false; }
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

function body(input: &ByteBuffer, table: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction): bool {
    const marks = newBuffer();
    if (!markTargets(&input, fn, &mut marks) || !signature(&mut out, id, fn)
        || !appendLiteral(out, " {") || !endLine(&mut out)) { return false; }
    if (fn.registers > 0) {
        if (!appendLiteral(out, "    int64_t r[") || !appendI32(fn.registers, &mut out)
            || !appendLiteral(out, "] = {0}; (void)r;") || !endLine(&mut out)) { return false; }
    }
    let i = 0;
    while (i < fn.parameters) {
        if (!appendLiteral(out, "    ") || !registerName(&mut out, i) || !appendLiteral(out, " = a")
            || !appendI32(i, &mut out) || !appendLiteral(out, ";") || !endLine(&mut out)) { return false; }
        i = i + 1;
    }
    let pos = fn.code;
    i = 0;
    while (i < fn.instructions) {
        if (linkWord(&marks, i * 4) == 1) {
            if (!labelName(&mut out, i) || !appendLiteral(out, ":") || !endLine(&mut out)) { return false; }
        }
        if (!appendLiteral(out, "    ") || !emitInstruction(&input, pos + 12, fn, &table, &mut out)
            || !endLine(&mut out)) { return false; }
        pos = instructionEnd(&input, pos + 12);
        i = i + 1;
    }
    return appendLiteral(out, "    abort();") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

export function emitC11(input: &ByteBuffer, out: &mut ByteBuffer): bool {
    const table = newBuffer();
    const entry = indexLinkIr(&input, &mut table);
    if (entry < 0 || !preamble(&mut out)) { return false; }
    const count = byteLength(table) / 24;
    let i = 0;
    while (i < count) {
        if (!signature(&mut out, i, functionRow(&table, i)) || !appendLiteral(out, ";")
            || !endLine(&mut out)) { return false; }
        i = i + 1;
    }
    i = 0;
    while (i < count) {
        if (!body(&input, &table, &mut out, i, functionRow(&table, i))) { return false; }
        i = i + 1;
    }
    return appendLiteral(out, "int main(void) { return (int)")
        && functionName(&mut out, entry) && appendLiteral(out, "(); }") && endLine(&mut out);
}
