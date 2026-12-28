import { appendLiteral, byteAt } from "std/bytes";
import { repeatByte } from "std/buffer";
import { appendI32, appendI64 } from "std/num";

export function endLine(output: &mut ByteBuffer): bool {
    return repeatByte(10, 1, &mut output);
}

export function registerName(output: &mut ByteBuffer, index: i32): bool {
    return appendLiteral(output, "r[") && appendI32(index, &mut output) && appendLiteral(output, "]");
}

export function functionName(output: &mut ByteBuffer, index: i32): bool {
    return appendLiteral(output, "dm_f") && appendI32(index, &mut output);
}

export function resultType(output: &mut ByteBuffer, index: i32): bool {
    return appendLiteral(output, "struct dm_result") && appendI32(index, &mut output);
}

export function labelName(output: &mut ByteBuffer, index: i32): bool {
    return appendLiteral(output, "dm_pc") && appendI32(index, &mut output);
}

export function constant(output: &mut ByteBuffer, value: i64): bool {
    if (value == -9223372036854775808) { return appendLiteral(output, "INT64_MIN"); }
    return appendI64(value, &mut output) && appendLiteral(output, "LL");
}

// A numeric C compound literal keeps text bytes out of C token syntax.
export function byteString(input: &ByteBuffer, start: i32, length: i32, out: &mut ByteBuffer): bool {
    if (!appendLiteral(out, "(const char *)(const unsigned char[]){")) { return false; }
    let i = 0;
    while (i < length) {
        const byte = byteAt(input, start + i);
        if (byte == 0 || !appendI32(byte, &mut out) || !appendLiteral(out, ",")) { return false; }
        i = i + 1;
    }
    return appendLiteral(out, "0}");
}

// Keep checked arithmetic and narrowing identical across C optimization levels.
function declarations(out: &mut ByteBuffer): bool {
    return appendLiteral(out, "#include <stdint.h>") && endLine(&mut out)
        && appendLiteral(out, "#include <stdlib.h>") && endLine(&mut out)
        && appendLiteral(out, "#include <stdio.h>") && endLine(&mut out)
        && appendLiteral(out, "#ifdef __APPLE__") && endLine(&mut out)
        && appendLiteral(out, "#define DM_SYMBOL ") && repeatByte(34, 1, &mut out)
        && appendLiteral(out, "_") && repeatByte(34, 1, &mut out) && endLine(&mut out)
        && appendLiteral(out, "#else") && endLine(&mut out)
        && appendLiteral(out, "#define DM_SYMBOL ") && repeatByte(34, 2, &mut out) && endLine(&mut out)
        && appendLiteral(out, "#endif") && endLine(&mut out)
        && appendLiteral(out, "#define DM_CHECK(x) do { if (!(x)) __builtin_trap(); } while (0)") && endLine(&mut out)
        && appendLiteral(out, "static inline __attribute__((unused)) int64_t dm_narrow(int64_t value) {") && endLine(&mut out)
        && appendLiteral(out, "    DM_CHECK(value >= INT32_MIN && value <= INT32_MAX); return value;") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

function arithmetic(out: &mut ByteBuffer): bool {
    return appendLiteral(out, "static inline __attribute__((unused)) int64_t dm_binary(int op, int narrow, int64_t a, int64_t b) {") && endLine(&mut out)
        && appendLiteral(out, "    int64_t r;") && endLine(&mut out)
        && appendLiteral(out, "    switch (op) {") && endLine(&mut out)
        && appendLiteral(out, "    case 0: DM_CHECK(!__builtin_add_overflow(a, b, &r)); break;") && endLine(&mut out)
        && appendLiteral(out, "    case 1: DM_CHECK(!__builtin_sub_overflow(a, b, &r)); break;") && endLine(&mut out)
        && appendLiteral(out, "    case 2: DM_CHECK(!__builtin_mul_overflow(a, b, &r)); break;") && endLine(&mut out)
        && appendLiteral(out, "    case 3: case 4:") && endLine(&mut out)
        && appendLiteral(out, "        DM_CHECK(b != 0 && !(b == -1 && (a == INT64_MIN || (narrow && a == INT32_MIN))));") && endLine(&mut out)
        && appendLiteral(out, "        r = op == 3 ? a / b : a % b; break;") && endLine(&mut out)
        && appendLiteral(out, "    case 6: return a == b;") && endLine(&mut out)
        && appendLiteral(out, "    case 7: return a != b;") && endLine(&mut out)
        && appendLiteral(out, "    case 8: return a < b;") && endLine(&mut out)
        && appendLiteral(out, "    case 9: return a <= b;") && endLine(&mut out)
        && appendLiteral(out, "    case 10: return a > b;") && endLine(&mut out)
        && appendLiteral(out, "    case 11: return a >= b;") && endLine(&mut out)
        && appendLiteral(out, "    default: __builtin_trap();") && endLine(&mut out)
        && appendLiteral(out, "    }") && endLine(&mut out)
        && appendLiteral(out, "    DM_CHECK(!narrow || (r >= INT32_MIN && r <= INT32_MAX));") && endLine(&mut out)
        && appendLiteral(out, "    return r;") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}

export function preamble(out: &mut ByteBuffer, runtime: bool): bool {
    if (runtime && (!appendLiteral(out, "#include <doom_runtime.h>") || !endLine(&mut out))) { return false; }
    return declarations(&mut out) && arithmetic(&mut out)
        && appendLiteral(out, "static inline __attribute__((unused)) int64_t dm_index(int64_t i, int length) {") && endLine(&mut out)
        && appendLiteral(out, "    DM_CHECK(i >= 0 && i < length); return i;") && endLine(&mut out)
        && appendLiteral(out, "}") && endLine(&mut out);
}
