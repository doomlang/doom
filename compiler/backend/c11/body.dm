import { appendLiteral, byteAt, byteLength, setI32LE, truncateBytes } from "std/bytes";
import { repeatByte } from "std/buffer";
import { appendI32 } from "std/num";
import { CFunction, instructionEnd, linkWord } from "./layout.dm";
import { endLine, functionName, labelName, resultType } from "./text.dm";
import { emitInstruction } from "./instructions.dm";
import { scalarType } from "./linkage.dm";
import { internalType, operand, pointerTag } from "./registers.dm";

export function signature(input: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction, external: bool): bool {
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

function bodyHeader(input: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction, external: bool): bool {
    if (!signature(&input, &mut out, id, fn, external)
        || !appendLiteral(out, " {") || !endLine(&mut out)) { return false; }
    if (fn.registers > 0) {
        if (!appendLiteral(out, "    int64_t r[") || !appendI32(fn.registers, &mut out)
            || !appendLiteral(out, "] = {0}; (void)r;") || !endLine(&mut out)) { return false; }
    }
    return true;
}

function registerDeclaration(input: &ByteBuffer, out: &mut ByteBuffer, fn: CFunction, register: i32): bool {
    const tag = byteAt(input, fn.types + register);
    if (!pointerTag(tag)) { return true; }
    return appendLiteral(out, "    ") && internalType(&mut out, tag)
        && appendLiteral(out, " ") && operand(&input, &mut out, fn, register)
        && appendLiteral(out, " = NULL; (void)") && operand(&input, &mut out, fn, register)
        && appendLiteral(out, ";") && endLine(&mut out);
}

// Resume at the next complete declaration, assignment, or instruction.
// The soft threshold leaves room for the last line to exceed it. In
// particular, an escaped 4096-byte literal can add more than 16 KiB.
export function bodyChunk(input: &ByteBuffer, table: &ByteBuffer, out: &mut ByteBuffer,
                          rows: &mut ByteBuffer, id: i32, fn: CFunction, external: bool, cursor: i32): i32 {
    let next = cursor;
    if (next == 0) {
        truncateBytes(rows, 0);
        if (!indexBody(&input, fn, &mut rows) || !bodyHeader(&input, &mut out, id, fn, external)) { return -1; }
        next = 1;
    }
    const registerEnd = 1 + fn.registers;
    const parameterEnd = registerEnd + fn.parameters;
    const instructionEnd = parameterEnd + fn.instructions;
    while (next < registerEnd) {
        if (byteLength(out) >= 65536) { return next; }
        if (!registerDeclaration(&input, &mut out, fn, next - 1)) { return -1; }
        next = next + 1;
    }
    while (next < parameterEnd) {
        if (byteLength(out) >= 65536) { return next; }
        const i = next - registerEnd;
        if (!appendLiteral(out, "    ") || !operand(&input, &mut out, fn, i) || !appendLiteral(out, " = a")
            || !appendI32(i, &mut out) || !appendLiteral(out, ";") || !endLine(&mut out)) { return -1; }
        next = next + 1;
    }
    while (next < instructionEnd) {
        if (byteLength(out) >= 65536) { return next; }
        const i = next - parameterEnd;
        const row = linkWord(&rows, i * 4);
        if (row % 2 == 1) {
            if (!labelName(&mut out, i) || !appendLiteral(out, ":") || !endLine(&mut out)) { return -1; }
        }
        if (!appendLiteral(out, "    ") || !emitInstruction(&input, row / 2, id, fn, &table, &mut out)
            || !endLine(&mut out)) { return -1; }
        next = next + 1;
    }
    if (!appendLiteral(out, "    __builtin_trap();") || !endLine(&mut out)
        || !appendLiteral(out, "}") || !endLine(&mut out)) { return -1; }
    return 0;
}
