import { byteOrEof, byteLength, pushI32LE, setI32LE } from "std/bytes";
import { readU32LE } from "std/binary";
import { bytecodeVersion } from "../constant_bytecode.dm";

export struct CFunction {
    parameters: i32;
    result: i32;
    results: i32;
    types: i32;
    registers: i32;
    code: i32;
    instructions: i32;
    name: i32;
    nameLength: i32;
    abi: i32;
}

export function linkWord(input: &ByteBuffer, offset: i32): i32 {
    const word = readU32LE(&input, offset);
    if (!word.valid) { return -1; }
    if (word.value > 2147483647) { return (word.value - 4294967296) as i32; }
    return word.value as i32;
}

export function functionRow(table: &ByteBuffer, index: i32): CFunction {
    const row = 4 + index * 40;
    return CFunction {
        parameters: linkWord(&table, row), result: linkWord(&table, row + 4),
        types: linkWord(&table, row + 8), registers: linkWord(&table, row + 12),
        code: linkWord(&table, row + 16), instructions: linkWord(&table, row + 20),
        name: linkWord(&table, row + 24), nameLength: linkWord(&table, row + 28),
        abi: linkWord(&table, row + 32), results: linkWord(&table, row + 36),
    };
}

export function functionRows(table: &ByteBuffer): i32 { return (byteLength(table) - 4) / 40; }

function scalar(tag: i32): bool { return tag >= 1 && tag <= 3; }

// Number of register operands, including the result if present.
export function runtimeWords(op: i32): i32 {
    if (op == 14 || op == 15 || op == 26 || op == 29) { return 1; }
    if (op == 12 || op == 13 || op == 16 || op == 18 || op == 19 || op == 21
        || op == 24 || op == 25 || (op >= 37 && op <= 39) || op == 42) { return 2; }
    if (op == 17 || op == 22 || op == 23 || (op >= 31 && op <= 36)) { return 3; }
    if (op == 30 || op == 43) { return 4; }
    if (op == 44) { return 5; }
    return 0;
}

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
    } else if (op == 1 || op == 4 || op == 11) {
        size = 9;
    } else if (op == 2 || op == 6) {
        size = 10;
    } else if (op == 3 || op == 28) {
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
    } else if (op == 10) {
        const length = linkWord(&input, offset + 6);
        if (length <= 0 || length > 4096) { return -1; }
        size = 10 + length;
    } else if (op == 20) {
        size = 10;
    } else if (op == 45) {
        const length = linkWord(&input, offset + 9);
        if (length < 0 || length > 4096) { return -1; }
        size = 13 + length;
    } else {
        const operands = runtimeWords(op);
        if (operands == 0) { return -1; }
        size = 1 + operands * 4;
    }
    if (size > byteLength(input) - offset) { return -1; }
    return offset + size;
}

// The input is link IR emitted in this compiler invocation. Walk its layout
// before emitting any C and stop on unsupported registers or instructions.
export function indexLinkIr(input: &ByteBuffer, table: &mut ByteBuffer): i32 {
    if (byteLength(input) < 16 || linkWord(&input, 0) != 4803652 ||
        linkWord(&input, 4) != bytecodeVersion()) { return -2; }
    const entry = linkWord(&input, 8);
    const count = linkWord(&input, 12);
    if (entry < -1 || entry >= count || count < 0 || count > byteLength(input) / 20) { return -2; }
    pushI32LE(table, 0); // Whether the translation unit uses the host runtime.
    let usesRuntime = false;
    let pos = 16;
    let id = 0;
    while (id < count) {
        const name = linkWord(&input, pos);
        if (name <= 0 || name >= byteLength(input) - pos - 4) { return -2; }
        const nameStart = pos + 4;
        pos = nameStart + name;
        const abi = byteOrEof(input, pos);
        if (abi < 0 || abi > 2 || (abi == 1 && id == entry)) { return -2; }
        const parameters = linkWord(&input, pos + 1);
        const results = linkWord(&input, pos + 5);
        if (results < 0 || results > 64 || parameters < 0 || (abi != 0 && results > 1)) { return -2; }
        let result = 0;
        if (results > 0) { result = byteOrEof(input, pos + 9); }
        let field = 0;
        while (field < results) {
            const type = byteOrEof(input, pos + 9 + field);
            if (!scalar(type) || (abi != 0 && type == 1)) { return -2; }
            field = field + 1;
        }
        if (id == entry && (parameters != 0 || results != 1 || result != 2)) { return -2; }
        const registers = linkWord(&input, pos + 9 + results);
        const types = pos + 13 + results;
        if (registers < parameters || registers > byteLength(input) - types) { return -2; }
        let i = 0;
        while (i < registers) {
            const type = byteOrEof(input, types + i);
            if (!scalar(type) && (type < 4 || (type > 7 && type != 9))) { return -2; }
            if (abi != 0 && i < parameters && type != 2 && type != 3) { return -2; }
            if (type >= 4) { usesRuntime = true; }
            i = i + 1;
        }
        const instructions = linkWord(&input, types + registers);
        pos = types + registers + 4;
        if (abi == 1) {
            if (instructions != 0 || registers != parameters) { return -2; }
        } else if (instructions <= 0 || instructions > (byteLength(input) - pos) / 17) { return -2; }
        if (byteLength(table) > 1048536) { return -2; }
        pushI32LE(table, parameters);
        pushI32LE(table, result);
        pushI32LE(table, types);
        pushI32LE(table, registers);
        pushI32LE(table, pos);
        pushI32LE(table, instructions);
        pushI32LE(table, nameStart);
        pushI32LE(table, name);
        pushI32LE(table, abi);
        pushI32LE(table, results);
        i = 0;
        while (i < instructions) {
            if (byteOrEof(input, pos + 12) == 26) { usesRuntime = true; }
            pos = instructionEnd(&input, pos + 12);
            if (pos < 0) { return -2; }
            i = i + 1;
        }
        id = id + 1;
    }
    if (pos != byteLength(input)) { return -2; }
    if (usesRuntime) { setI32LE(table, 0, 1); }
    return entry;
}
