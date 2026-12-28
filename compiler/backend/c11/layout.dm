import { byteOrEof, byteLength, pushI32LE } from "std/bytes";
import { readU32LE } from "std/binary";
import { bytecodeVersion } from "../constant_bytecode.dm";

export struct CFunction {
    parameters: i32;
    result: i32;
    types: i32;
    registers: i32;
    code: i32;
    instructions: i32;
}

export function linkWord(input: &ByteBuffer, offset: i32): i32 {
    const word = readU32LE(&input, offset);
    if (!word.valid) { return -1; }
    if (word.value > 2147483647) { return (word.value - 4294967296) as i32; }
    return word.value as i32;
}

export function functionRow(table: &ByteBuffer, index: i32): CFunction {
    const row = index * 24;
    return CFunction {
        parameters: linkWord(&table, row), result: linkWord(&table, row + 4),
        types: linkWord(&table, row + 8), registers: linkWord(&table, row + 12),
        code: linkWord(&table, row + 16), instructions: linkWord(&table, row + 20),
    };
}

function scalar(tag: i32): bool { return tag >= 1 && tag <= 3; }

// The opcode follows the 12-byte source span.
export function instructionEnd(input: &ByteBuffer, offset: i32): i32 {
    const op = byteOrEof(input, offset);
    let size = 0;
    if (op == 0) {
        const type = byteOrEof(input, offset + 5);
        if (!scalar(type)) { return -1; }
        size = 7;
        if (type == 2) { size = 10; }
        if (type == 3) { size = 14; }
    } else if (op == 1 || op == 4) {
        size = 9;
    } else if (op == 2 || op == 6) {
        size = 10;
    } else if (op == 3) {
        size = 14;
    } else if (op == 5) {
        const args = linkWord(&input, offset + 9);
        if (args < 0 || args > (byteLength(input) - offset - 13) / 4) { return -1; }
        size = 13 + args * 4;
    } else if (op == 7 || op == 8) {
        size = 5;
    } else if (op == 9) {
        size = 17;
    } else if (op == 27) {
        const length = linkWord(&input, offset + 1);
        if (length < 0 || length > 4096) { return -1; }
        size = 5 + length;
    } else { return -1; }
    if (size > byteLength(input) - offset) { return -1; }
    return offset + size;
}

// The input is link IR emitted in this compiler invocation. Walk its layout
// before emitting any C and stop on unsupported registers or instructions.
export function indexLinkIr(input: &ByteBuffer, table: &mut ByteBuffer): i32 {
    if (byteLength(input) < 16 || linkWord(&input, 0) != 4803652 ||
        linkWord(&input, 4) != bytecodeVersion()) { return -1; }
    const entry = linkWord(&input, 8);
    const count = linkWord(&input, 12);
    if (entry < 0 || entry >= count || count > byteLength(input) / 20) { return -1; }
    let pos = 16;
    let id = 0;
    while (id < count) {
        const name = linkWord(&input, pos);
        if (name <= 0 || name >= byteLength(input) - pos - 4) { return -1; }
        pos = pos + 4 + name;
        if (byteOrEof(input, pos) != 0) { return -1; }
        const parameters = linkWord(&input, pos + 1);
        const results = linkWord(&input, pos + 5);
        if (results < 0 || results > 1 || parameters < 0) { return -1; }
        let result = 0;
        if (results == 1) {
            result = byteOrEof(input, pos + 9);
            if (!scalar(result)) { return -1; }
        }
        if (id == entry && (parameters != 0 || result != 2)) { return -1; }
        const registers = linkWord(&input, pos + 9 + results);
        const types = pos + 13 + results;
        if (registers < parameters || registers > byteLength(input) - types) { return -1; }
        let i = 0;
        while (i < registers) {
            if (!scalar(byteOrEof(input, types + i))) { return -1; }
            i = i + 1;
        }
        const instructions = linkWord(&input, types + registers);
        pos = types + registers + 4;
        if (instructions <= 0 || instructions > (byteLength(input) - pos) / 17) { return -1; }
        if (byteLength(table) > 1048552) { return -1; }
        pushI32LE(table, parameters);
        pushI32LE(table, result);
        pushI32LE(table, types);
        pushI32LE(table, registers);
        pushI32LE(table, pos);
        pushI32LE(table, instructions);
        i = 0;
        while (i < instructions) {
            pos = instructionEnd(&input, pos + 12);
            if (pos < 0) { return -1; }
            i = i + 1;
        }
        id = id + 1;
    }
    if (pos != byteLength(input)) { return -1; }
    return entry;
}
