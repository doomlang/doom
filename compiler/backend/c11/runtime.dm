import { appendLiteral, byteAt } from "std/bytes";
import { appendI32 } from "std/num";
import { CFunction, linkWord, runtimeWords } from "./layout.dm";
import { assignment, operand } from "./registers.dm";
import { byteString } from "./text.dm";

function runtimeName(out: &mut ByteBuffer, op: i32): bool {
    if (!appendLiteral(out, "doom_m5_")) { return false; }
    if (op == 14) { return appendLiteral(out, "drop"); }
    if (op == 15) { return appendLiteral(out, "new"); }
    if (op == 16) { return appendLiteral(out, "push"); }
    if (op == 17 || op == 22) { return appendLiteral(out, "at"); }
    if (op == 18) { return appendLiteral(out, "len"); }
    if (op == 19) { return appendLiteral(out, "arg"); }
    if (op == 21) { return appendLiteral(out, "word"); }
    if (op == 23) { return appendLiteral(out, "set_word"); }
    if (op == 24) { return appendLiteral(out, "truncate"); }
    if (op == 26) { return appendLiteral(out, "arg_count"); }
    if (op == 29) { return appendLiteral(out, "print_bytes"); }
    return false;
}

export function emitRuntime(input: &ByteBuffer, pos: i32, fn: CFunction, out: &mut ByteBuffer): bool {
    const op = byteAt(input, pos);
    const dest = linkWord(&input, pos + 1);
    if (op == 45) {
        return assignment(&input, &mut out, fn, dest) && appendLiteral(out, "doom_m5_append_literal(")
            && operand(&input, &mut out, fn, linkWord(&input, pos + 5)) && appendLiteral(out, ", ")
            && byteString(&input, pos + 13, linkWord(&input, pos + 9), &mut out)
            && appendLiteral(out, ");");
    }
    const status = op == 16 || op == 21 || op == 23 || op == 24 || op == 29;
    const writes = !status && op != 14;
    if (status && !appendLiteral(out, "DM_CHECK(")) { return false; }
    if (writes && !assignment(&input, &mut out, fn, dest)) { return false; }
    if (!runtimeName(&mut out, op) || !appendLiteral(out, "(")) { return false; }

    let first = 0;
    if (writes) { first = 1; }
    let i = first;
    while (i < runtimeWords(op)) {
        if ((i > first && !appendLiteral(out, ", "))
            || !operand(&input, &mut out, fn, linkWord(&input, pos + 1 + i * 4))) { return false; }
        i = i + 1;
    }
    if (status) { return appendLiteral(out, ") == 0);"); }
    if (!appendLiteral(out, ");")) { return false; }
    if (op == 15 || op == 19 || op == 17) {
        if (!appendLiteral(out, " DM_CHECK(") || !operand(&input, &mut out, fn, dest)) { return false; }
        if (op == 17) { return appendLiteral(out, " >= 0);"); }
        return appendLiteral(out, " != NULL);");
    }
    return true;
}
