import { byteAt, byteLength, pushByte, pushI32LE, newBuffer } from "std/bytes";
import { readNode, readWord } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { scalarType } from "./types.dm";

export struct FunctionSymbol {
    node: i32;
    name: i32;
    length: i32;
    parameters: i32;
    result: i32;
    parameterStart: i32;
}

export function previous(arena: &ByteBuffer, last: i32): i32 {
    let count = 1;
    let index = last;
    while (count > 0) {
        const node = readNode(&arena, index);
        count = count - 1 + node.children;
        index = index - 1;
    }
    return index;
}

export function reverseChildren(arena: &ByteBuffer, root: i32, output: &mut ByteBuffer): void {
    let child = root - 1;
    let remaining = readNode(&arena, root).children;
    while (remaining > 0) {
        pushI32LE(output, child);
        child = previous(&arena, child);
        remaining = remaining - 1;
    }
}

export function equalName(source: &ByteBuffer, token: Token, start: i32, length: i32): bool {
    if (token.end - token.start != length) { return false; }
    let i = 0;
    while (i < length) {
        if (byteAt(source, token.start + i) != byteAt(source, start + i)) { return false; }
        i = i + 1;
    }
    return true;
}

export function functionAt(symbols: &ByteBuffer, index: i32): FunctionSymbol {
    const offset = index * 24;
    return FunctionSymbol {
        node: readWord(&symbols, offset), name: readWord(&symbols, offset + 4),
        length: readWord(&symbols, offset + 8), parameters: readWord(&symbols, offset + 12),
        result: readWord(&symbols, offset + 16), parameterStart: readWord(&symbols, offset + 20),
    };
}

export function resolveFunction(source: &ByteBuffer, symbols: &ByteBuffer, name: Token): i32 {
    let index = 0;
    const count = byteLength(symbols) / 24;
    while (index < count) {
        const symbol = functionAt(&symbols, index);
        if (equalName(&source, name, symbol.name, symbol.length)) { return index; }
        index = index + 1;
    }
    return -1;
}

export function collectFunctions(source: &ByteBuffer, arena: &ByteBuffer, symbols: &mut ByteBuffer, signature: &mut ByteBuffer): i32 {
    const root = byteLength(arena) / 16 - 1;
    const declarations = newBuffer();
    reverseChildren(&arena, root, &mut declarations);
    let remaining = byteLength(declarations) / 4;
    let entry = -1;
    while (remaining > 0) {
        remaining = remaining - 1;
        const index = readWord(&declarations, remaining * 4);
        const info = readNode(&arena, index);
        if (info.kind != 201 || info.children < 2) { return -1; }
        const start = nextToken(&source, info.start);
        if (start.kind != 201) { return -1; }
        const name = nextToken(&source, start.end);
        if (resolveFunction(&source, &symbols, name) >= 0) { return -1; }
        const type = readNode(&arena, previous(&arena, index - 1));
        const result = scalarType(&source, type.start, type.end);
        if (result < 0) { return -1; }
        const parameters = info.children - 2;
        const reversed = newBuffer();
        let param = previous(&arena, previous(&arena, index - 1));
        let p = 0;
        while (p < parameters) {
            const type = readNode(&arena, param - 1);
            const tag = scalarType(&source, type.start, type.end);
            if (tag <= 0) { return -1; }
            pushByte(reversed, tag);
            param = previous(&arena, param);
            p = p + 1;
        }
        const parameterStart = byteLength(signature);
        while (p > 0) {
            p = p - 1;
            pushByte(signature, byteAt(reversed, p));
        }
        if (name.end - name.start == 4 && byteAt(source, name.start) == 109
            && byteAt(source, name.start + 1) == 97 && byteAt(source, name.start + 2) == 105
            && byteAt(source, name.start + 3) == 110 && parameters == 0 && result == 2) {
            entry = byteLength(symbols) / 24;
        }
        pushI32LE(symbols, index);
        pushI32LE(symbols, name.start);
        pushI32LE(symbols, name.end - name.start);
        pushI32LE(symbols, parameters);
        pushI32LE(symbols, result);
        pushI32LE(symbols, parameterStart);
    }
    return entry;
}
