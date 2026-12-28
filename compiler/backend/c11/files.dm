import { appendLiteral, byteAt } from "std/bytes";
import { appendI32 } from "std/num";
import { CFunction, linkWord } from "./layout.dm";
import { assignment, operand } from "./registers.dm";
import { byteString, endLine } from "./text.dm";

export function filePreamble(out: &mut ByteBuffer): bool {
    return appendLiteral(out, "static inline __attribute__((unused)) FILE *dm_open(const char *path, int writing) {") && endLine(&mut out)
        && appendLiteral(out, "    DM_CHECK(path != NULL);") && endLine(&mut out)
        && appendLiteral(out, "    const char *mode = writing ? (const char[]){119,98,120,0} : (const char[]){114,98,0};") && endLine(&mut out)
        && appendLiteral(out, "    FILE *file = fopen(path, mode); DM_CHECK(file != NULL); return file;") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

export function emitLegacyFile(input: &ByteBuffer, pos: i32, fn: CFunction, out: &mut ByteBuffer): bool {
    const op = byteAt(input, pos);
    if (op == 10 || op == 20) {
        const mode = byteAt(input, pos + 1);
        if (mode > 1 || !assignment(&input, &mut out, fn, linkWord(&input, pos + 2))
            || !appendLiteral(out, "dm_open(")) { return false; }
        if (op == 10) {
            if (!byteString(&input, pos + 10, linkWord(&input, pos + 6), &mut out)) { return false; }
        } else if (!appendLiteral(out, "doom_m5_path(")
            || !operand(&input, &mut out, fn, linkWord(&input, pos + 6))
            || !appendLiteral(out, ")")) { return false; }
        return appendLiteral(out, ", ") && appendI32(mode, &mut out) && appendLiteral(out, ");");
    }
    const first = linkWord(&input, pos + 1);
    const second = linkWord(&input, pos + 5);
    if (op == 12) {
        return assignment(&input, &mut out, fn, first) && appendLiteral(out, "fgetc(")
            && operand(&input, &mut out, fn, second) && appendLiteral(out, "); DM_CHECK(!ferror(")
            && operand(&input, &mut out, fn, second) && appendLiteral(out, "));");
    }
    return appendLiteral(out, "DM_CHECK((uint64_t)") && operand(&input, &mut out, fn, second)
        && appendLiteral(out, " <= 255); DM_CHECK(fputc(") && operand(&input, &mut out, fn, second)
        && appendLiteral(out, ", ") && operand(&input, &mut out, fn, first)
        && appendLiteral(out, ") >= 0);");
}
