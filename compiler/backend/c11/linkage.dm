import { appendLiteral, byteAt, byteLength, newBuffer, truncateBytes } from "std/bytes";
import { isIdentifierStart, isIdentifierContinue } from "std/ascii";
import { appendRange, startsWithBytes, findByte } from "std/buffer";
import { CFunction } from "./layout.dm";

export function scalarType(out: &mut ByteBuffer, tag: i32): bool {
    if (tag == 0) { return appendLiteral(out, "void"); }
    if (tag == 2) { return appendLiteral(out, "int32_t"); }
    if (tag == 3) { return appendLiteral(out, "int64_t"); }
    return false;
}

// The frontend has already checked signature compatibility across modules.
// Validate the spelling before placing a linker name inside a C string.
export function allowedSymbol(input: &ByteBuffer, fn: CFunction, runtime: bool): bool {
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
    const reserved = newBuffer();
    if (!appendLiteral(reserved, "|puts|fflush|stdout|__stdoutp|")) { return false; }
    if (runtime && !appendLiteral(reserved, "calloc|free|realloc|memchr|memcpy|strlen|realpath|open|read|write|close|mkdir|mkstemp|rename|unlink|strrchr|__error|__errno_location|fwrite|opendir|readdir|closedir|dirfd|lstat|fstat|fstatat|strcmp|fopen|fgetc|fputc|ferror|fclose|CC_SHA256|CC_SHA256_Init|CC_SHA256_Update|CC_SHA256_Final|SHA256|EVP_sha256|EVP_MD_CTX_new|EVP_MD_CTX_free|EVP_DigestInit_ex|EVP_DigestUpdate|EVP_DigestFinal_ex|")) { return false; }
    const length = byteLength(name);
    let at = 1;
    while (at < byteLength(reserved)) {
        const end = findByte(&reserved, 124, at);
        if (end < 0) { break; }
        if (end - at == length) {
            let i = 0;
            while (i < length && byteAt(name, i) == byteAt(reserved, at + i)) { i = i + 1; }
            if (i == length) { return false; }
        }
        at = end + 1;
    }
    return true;
}
