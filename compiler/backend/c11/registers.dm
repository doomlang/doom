import { appendLiteral, byteAt } from "std/bytes";
import { appendI32 } from "std/num";
import { CFunction } from "./layout.dm";
import { registerName } from "./text.dm";

export function pointerTag(tag: i32): bool { return tag >= 4 && tag <= 7; }

export function internalType(out: &mut ByteBuffer, tag: i32): bool {
    if (tag == 4) { return appendLiteral(out, "FILE *"); }
    if (tag == 5 || tag == 7) { return appendLiteral(out, "struct doom_buffer *"); }
    if (tag == 6) { return appendLiteral(out, "const struct doom_buffer *"); }
    return appendLiteral(out, "int64_t");
}

export function operand(input: &ByteBuffer, out: &mut ByteBuffer, fn: CFunction, index: i32): bool {
    if (index < 0 || index >= fn.registers) { return false; }
    if (pointerTag(byteAt(input, fn.types + index))) {
        return appendLiteral(out, "p") && appendI32(index, &mut out);
    }
    return registerName(&mut out, index);
}

export function assignment(input: &ByteBuffer, out: &mut ByteBuffer, fn: CFunction, index: i32): bool {
    return operand(&input, &mut out, fn, index) && appendLiteral(out, " = ");
}
