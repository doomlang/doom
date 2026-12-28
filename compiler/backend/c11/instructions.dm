import { appendLiteral, byteAt } from "std/bytes";
import { readU32LE } from "std/binary";
import { appendI32 } from "std/num";
import { CFunction, functionRow, functionRows, linkWord } from "./layout.dm";
import { constant, functionName, labelName, registerName } from "./text.dm";

function operand(out: &mut ByteBuffer, fn: CFunction, index: i32): bool {
    return index >= 0 && index < fn.registers && registerName(&mut out, index);
}

function assignment(out: &mut ByteBuffer, fn: CFunction, index: i32): bool {
    return operand(&mut out, fn, index) && appendLiteral(out, " = ");
}

function call(input: &ByteBuffer, pos: i32, fn: CFunction, table: &ByteBuffer, out: &mut ByteBuffer): bool {
    const dest = linkWord(&input, pos + 1);
    const target = linkWord(&input, pos + 5);
    const count = linkWord(&input, pos + 9);
    if (target < 0 || target >= functionRows(&table)) { return false; }
    const callee = functionRow(&table, target);
    if (count != callee.parameters || (dest == -1) != (callee.result == 0)) { return false; }
    if (dest != -1 && !assignment(&mut out, fn, dest)) { return false; }
    if (!functionName(&mut out, target) || !appendLiteral(out, "(")) { return false; }
    let i = 0;
    while (i < count) {
        if ((i > 0 && !appendLiteral(out, ", ")) ||
            !operand(&mut out, fn, linkWord(&input, pos + 13 + i * 4))) { return false; }
        i = i + 1;
    }
    return appendLiteral(out, ");");
}

function printLine(input: &ByteBuffer, pos: i32, out: &mut ByteBuffer): bool {
    const length = linkWord(&input, pos + 1);
    if (!appendLiteral(out, "DM_CHECK(puts((const char *)(const unsigned char[]){")) { return false; }
    let i = 0;
    while (i < length) {
        const byte = byteAt(input, pos + 5 + i);
        if (byte == 0 || !appendI32(byte, &mut out) || !appendLiteral(out, ",")) { return false; }
        i = i + 1;
    }
    return appendLiteral(out, "0}) >= 0 && fflush(stdout) == 0);");
}

export function emitInstruction(input: &ByteBuffer, pos: i32, fn: CFunction, table: &ByteBuffer,
                                out: &mut ByteBuffer): bool {
    const op = byteAt(input, pos);
    if (op == 5) { return call(&input, pos, fn, &table, &mut out); }
    if (op == 27) { return printLine(&input, pos, &mut out); }
    if (op == 7) {
        return appendLiteral(out, "goto ") && labelName(&mut out, linkWord(&input, pos + 1))
            && appendLiteral(out, ";");
    }
    if (op == 6) {
        const when = byteAt(input, pos + 1);
        return (when == 0 || when == 1) && appendLiteral(out, "if (")
            && operand(&mut out, fn, linkWord(&input, pos + 2))
            && appendLiteral(out, " == ") && appendI32(when, &mut out)
            && appendLiteral(out, ") goto ") && labelName(&mut out, linkWord(&input, pos + 6))
            && appendLiteral(out, ";");
    }
    if (op == 8) {
        const value = linkWord(&input, pos + 1);
        if (fn.result == 0) {
            if (value != -1) { return false; }
            if (fn.abi == 2) { return appendLiteral(out, "return;"); }
            return appendLiteral(out, "return 0;");
        }
        return appendLiteral(out, "return ") && operand(&mut out, fn, value) && appendLiteral(out, ";");
    }

    let destOffset = 1;
    if (op == 2 || op == 3) { destOffset = 2; }
    const dest = linkWord(&input, pos + destOffset);
    if (!assignment(&mut out, fn, dest)) { return false; }
    const narrow = byteAt(input, fn.types + dest) == 2;
    let mode = 0;
    if (narrow) { mode = 1; }
    if (op == 0) {
        const tag = byteAt(input, pos + 5);
        let value: i64 = 0;
        if (tag == 1) { value = byteAt(input, pos + 6) as i64; }
        if (tag == 2) { value = linkWord(&input, pos + 6) as i64; }
        if (tag == 3) {
            const high = linkWord(&input, pos + 10) as i64;
            value = high * 4294967296 + readU32LE(&input, pos + 6).value;
        }
        if (!constant(&mut out, value)) { return false; }
    } else if (op == 1 || op == 4) {
        const cast = op == 4 && narrow;
        if (cast && !appendLiteral(out, "dm_narrow(")) { return false; }
        if (!operand(&mut out, fn, linkWord(&input, pos + 5))) { return false; }
        if (cast && !appendLiteral(out, ")")) { return false; }
    } else if (op == 2) {
        const operation = byteAt(input, pos + 1);
        if (operation == 5) {
            if (!appendLiteral(out, "!") || !operand(&mut out, fn, linkWord(&input, pos + 6))) { return false; }
        } else if (operation == 1) {
            if (!appendLiteral(out, "dm_binary(1, ") || !appendI32(mode, &mut out)
                || !appendLiteral(out, ", 0, ") || !operand(&mut out, fn, linkWord(&input, pos + 6))
                || !appendLiteral(out, ")")) { return false; }
        } else { return false; }
    } else if (op == 3) {
        const operation = byteAt(input, pos + 1);
        if (operation > 11 || operation == 5 || !appendLiteral(out, "dm_binary(")
            || !appendI32(operation, &mut out) || !appendLiteral(out, ", ")
            || !appendI32(mode, &mut out) || !appendLiteral(out, ", ")
            || !operand(&mut out, fn, linkWord(&input, pos + 6)) || !appendLiteral(out, ", ")
            || !operand(&mut out, fn, linkWord(&input, pos + 10))
            || !appendLiteral(out, ")")) { return false; }
    } else if (op == 9) {
        const base = linkWord(&input, pos + 5);
        const length = linkWord(&input, pos + 9);
        if (base < 0 || length <= 0 || length > fn.registers - base
            || !appendLiteral(out, "r[") || !appendI32(base, &mut out)
            || !appendLiteral(out, " + dm_index(") || !operand(&mut out, fn, linkWord(&input, pos + 13))
            || !appendLiteral(out, ", ") || !appendI32(length, &mut out)
            || !appendLiteral(out, ")]")) { return false; }
    } else { return false; }
    return appendLiteral(out, ";");
}
