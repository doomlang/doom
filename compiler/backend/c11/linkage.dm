import { appendLiteral, byteAt, newBuffer, truncateBytes } from "std/bytes";
import { isIdentifierStart, isIdentifierContinue } from "std/ascii";
import { appendRange, startsWithBytes, bytesEqual } from "std/buffer";
import { CFunction } from "./layout.dm";

export function scalarType(out: &mut ByteBuffer, tag: i32): bool {
    if (tag == 0) { return appendLiteral(out, "void"); }
    if (tag == 2) { return appendLiteral(out, "int32_t"); }
    if (tag == 3) { return appendLiteral(out, "int64_t"); }
    return false;
}

// The frontend has already checked signature compatibility across modules.
// Validate the spelling before placing a linker name inside a C string.
export function allowedSymbol(input: &ByteBuffer, fn: CFunction): bool {
    if (fn.abi == 0) { return true; }
    if (!isIdentifierStart(byteAt(input, fn.name))) { return false; }
    let i = 1;
    while (i < fn.nameLength) {
        if (!isIdentifierContinue(byteAt(input, fn.name + i))) { return false; }
        i = i + 1;
    }
    const name = newBuffer();
    const prefix = newBuffer();
    if (!appendRange(&input, fn.name, fn.name + fn.nameLength, &mut name)
        || !appendLiteral(prefix, "dm_") || startsWithBytes(&name, &prefix)) { return false; }
    truncateBytes(prefix, 0);
    if (!appendLiteral(prefix, "doom_m5_") || startsWithBytes(&name, &prefix)) { return false; }
    if (fn.abi != 2) { return true; }
    truncateBytes(prefix, 0);
    if (!appendLiteral(prefix, "puts") || bytesEqual(&name, &prefix)) { return false; }
    truncateBytes(prefix, 0);
    if (!appendLiteral(prefix, "fflush") || bytesEqual(&name, &prefix)) { return false; }
    truncateBytes(prefix, 0);
    if (!appendLiteral(prefix, "stdout") || bytesEqual(&name, &prefix)) { return false; }
    truncateBytes(prefix, 0);
    return appendLiteral(prefix, "__stdoutp") && !bytesEqual(&name, &prefix);
}
