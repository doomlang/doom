import { appendLiteral, byteAt } from "std/bytes";
import { appendI32 } from "std/num";
import { CFunction, linkWord } from "./layout.dm";
import { endLine, registerName } from "./text.dm";

// Read all lanes before writing so overlapping register ranges behave like
// the scalar VM. Use unsigned operations for the wrapping and bitwise steps.
export function simdPreamble(out: &mut ByteBuffer): bool {
    return appendLiteral(out, "static inline __attribute__((unused)) void dm_simd(int op, int64_t *out, const int64_t *a, const int64_t *b) {") && endLine(&mut out)
        && appendLiteral(out, "    int64_t lanes[4];") && endLine(&mut out)
        && appendLiteral(out, "    for (int i = 0; i < 4; ++i) {") && endLine(&mut out)
        && appendLiteral(out, "        uint32_t x = (uint32_t)a[i], y = (uint32_t)b[i], v;") && endLine(&mut out)
        && appendLiteral(out, "        switch (op) {") && endLine(&mut out)
        && appendLiteral(out, "        case 0: v = x + y; break;") && endLine(&mut out)
        && appendLiteral(out, "        case 1: v = x & y; break;") && endLine(&mut out)
        && appendLiteral(out, "        case 2: v = x | y; break;") && endLine(&mut out)
        && appendLiteral(out, "        case 3: v = x ^ y; break;") && endLine(&mut out)
        && appendLiteral(out, "        default: __builtin_trap();") && endLine(&mut out)
        && appendLiteral(out, "        }") && endLine(&mut out)
        && appendLiteral(out, "        lanes[i] = v <= INT32_MAX ? (int64_t)v : (int64_t)v - 4294967296LL;") && endLine(&mut out)
        && appendLiteral(out, "    }") && endLine(&mut out)
        && appendLiteral(out, "    for (int i = 0; i < 4; ++i) out[i] = lanes[i];") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

function vector(input: &ByteBuffer, fn: CFunction, start: i32, out: &mut ByteBuffer): bool {
    if (start < 0 || start > fn.registers - 4) { return false; }
    let lane = 0;
    while (lane < 4) {
        if (byteAt(input, fn.types + start + lane) != 2) { return false; }
        lane = lane + 1;
    }
    return appendLiteral(out, "&") && registerName(&mut out, start);
}

export function emitSimd(input: &ByteBuffer, pos: i32, fn: CFunction, out: &mut ByteBuffer): bool {
    const op = byteAt(input, pos + 1);
    return op <= 3 && appendLiteral(out, "dm_simd(") && appendI32(op, &mut out)
        && appendLiteral(out, ", ") && vector(&input, fn, linkWord(&input, pos + 2), &mut out)
        && appendLiteral(out, ", ") && vector(&input, fn, linkWord(&input, pos + 6), &mut out)
        && appendLiteral(out, ", ") && vector(&input, fn, linkWord(&input, pos + 10), &mut out)
        && appendLiteral(out, ");");
}
