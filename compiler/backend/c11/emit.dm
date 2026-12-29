import { appendLiteral, byteLength, newBuffer, truncateBytes } from "std/bytes";
import { printBytes, println } from "std/io";
import { tryOpenWrite, streamStatus, tryWriteChunk } from "std/fs";
import { appendRange, repeatByte } from "std/buffer";
import { appendI32 } from "std/num";
import { CFunction, functionRow, functionRows, indexLinkIr, linkWord } from "./layout.dm";
import { endLine, functionName, preamble, resultType } from "./text.dm";
import { bodyChunk, signature } from "./body.dm";
import { filePreamble } from "./files.dm";
import { simdPreamble } from "./simd.dm";
import { allowedSymbol } from "./linkage.dm";

function declaration(input: &ByteBuffer, out: &mut ByteBuffer, id: i32, fn: CFunction,
                     external: bool): bool {
    if (fn.results > 1) {
        if (!resultType(&mut out, id) || !appendLiteral(out, " { int64_t v[")
            || !appendI32(fn.results, &mut out) || !appendLiteral(out, "]; };") || !endLine(&mut out)) {
            return false;
        }
    }
    if (!signature(&input, &mut out, id, fn, external)) { return false; }
    if (external) {
        if (!appendLiteral(out, " __asm__(DM_SYMBOL ") || !repeatByte(34, 1, &mut out)
            || !appendRange(&input, fn.name, fn.name + fn.nameLength, &mut out)
            || !repeatByte(34, 1, &mut out) || !appendLiteral(out, ")")) { return false; }
    }
    return appendLiteral(out, ";") && endLine(&mut out);
}

function section(input: &ByteBuffer, table: &ByteBuffer, entry: i32, index: i32, out: &mut ByteBuffer): bool {
    const runtime = linkWord(&table, 0) == 1;
    const count = functionRows(&table);
    if (index == -1) {
        return preamble(&mut out, runtime) && simdPreamble(&mut out)
            && (!runtime || filePreamble(&mut out));
    }
    if (index < count) {
        const fn = functionRow(&table, index);
        return declaration(&input, &mut out, index, fn, fn.abi != 0 && index != entry);
    }
    if (entry == -1) { return true; }
    if (runtime) {
        if (!appendLiteral(out, "int main(int argc, char **argv) { doom_m5_set_args(argc, argv); ")) { return false; }
    } else if (!appendLiteral(out, "int main(void) { ")) { return false; }
    return appendLiteral(out, "return (int)") && functionName(&mut out, entry)
        && appendLiteral(out, "(); }") && endLine(&mut out);
}

// A zero cursor completes the section. A positive one resumes the body.
function sectionChunk(input: &ByteBuffer, table: &ByteBuffer, entry: i32, index: i32, cursor: i32,
                      out: &mut ByteBuffer, rows: &mut ByteBuffer): i32 {
    const count = functionRows(&table);
    if (index >= count && index < count * 2) {
        const id = index - count;
        const fn = functionRow(&table, id);
        if (fn.abi == 1) { return 0; }
        return bodyChunk(&input, &table, &mut out, &mut rows, id, fn, fn.abi == 2 && id != entry, cursor);
    }
    if (!section(&input, &table, entry, index, &mut out)) { return -1; }
    return 0;
}

function reportSection(input: &ByteBuffer, table: &ByteBuffer, index: i32, out: &mut ByteBuffer): i32 {
    truncateBytes(out, 0);
    if (!appendLiteral(out, "doomc: C11 could not emit ")) { return -1; }
    const count = functionRows(&table);
    if (index == -1) {
        if (!appendLiteral(out, "the preamble")) { return -1; }
    } else if (index == count * 2) {
        if (!appendLiteral(out, "the entry wrapper")) { return -1; }
    } else {
        let id = index;
        if (index < count) {
            if (!appendLiteral(out, "the declaration of ")) { return -1; }
        } else {
            id = index - count;
            if (!appendLiteral(out, "the body of ")) { return -1; }
        }
        const fn = functionRow(&table, id);
        if (!appendRange(&input, fn.name, fn.name + fn.nameLength, &mut out)) { return -1; }
    }
    if (!appendLiteral(out, " within supported operations and buffer limits")) { return -1; }
    printBytes(out);
    println("");
    return -2;
}

// Preflight every chunk before creating the destination. Then stream the
// same chunks to the exclusively created file.
export function writeC11(input: &ByteBuffer, path: &ByteBuffer): i32 {
    const table = newBuffer();
    const entry = indexLinkIr(&input, &mut table);
    if (entry < -1) { return -1; }
    const count = functionRows(&table);
    const last = count * 2;
    const runtime = linkWord(&table, 0) == 1;
    const chunk = newBuffer();
    let index = 0;
    while (index < count) {
        const fn = functionRow(&table, index);
        if (!allowedSymbol(&input, fn, runtime)) {
            if (!appendLiteral(chunk, "doomc: C11 symbol conflicts with the generated program or runtime: ")
                || !appendRange(&input, fn.name, fn.name + fn.nameLength, &mut chunk)) { return -1; }
            printBytes(chunk);
            println("");
            return -2;
        }
        index = index + 1;
    }
    const rows = newBuffer();
    let cursor = 0;
    index = -1;
    while (index <= last) {
        cursor = sectionChunk(&input, &table, entry, index, cursor, &mut chunk, &mut rows);
        if (cursor < 0) {
            return reportSection(&input, &table, index, &mut chunk);
        }
        truncateBytes(chunk, 0);
        if (cursor == 0) { index = index + 1; }
    }

    const file = tryOpenWrite(path);
    const status = streamStatus(file);
    if (status != 0) { return status; }
    index = -1;
    while (index <= last) {
        cursor = sectionChunk(&input, &table, entry, index, cursor, &mut chunk, &mut rows);
        if (cursor < 0) { return 6; }
        const length = byteLength(chunk);
        let offset = 0;
        while (offset < length) {
            const written = tryWriteChunk(file, chunk, offset, length);
            if (written < 0) { return -written; }
            if (written == 0) { return 6; }
            offset = offset + written;
        }
        truncateBytes(chunk, 0);
        if (cursor == 0) { index = index + 1; }
    }
    return 0;
}
