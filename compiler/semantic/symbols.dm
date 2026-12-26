import { byteAt, byteLength, pushByte, pushI32LE, newBuffer } from "std/bytes";
import { readNode, readWord, previous } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { intrinsic } from "./intrinsics.dm";
import { moduleAt, moduleCount } from "../frontend/modules.dm";
import { knownType, exportsType, ownerType, borrowType } from "./types.dm";

export struct FunctionSymbol {
    node: i32;
    name: i32;
    length: i32;
    parameters: i32;
    result: i32;
    parameterStart: i32;
    module: i32;
    exported: bool;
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
    const offset = index * 32;
    return FunctionSymbol {
        node: readWord(&symbols, offset), name: readWord(&symbols, offset + 4),
        length: readWord(&symbols, offset + 8), parameters: readWord(&symbols, offset + 12),
        result: readWord(&symbols, offset + 16), parameterStart: readWord(&symbols, offset + 20),
        module: readWord(&symbols, offset + 24), exported: readWord(&symbols, offset + 28) != 0,
    };
}

export function functionCount(symbols: &ByteBuffer): i32 {
    return byteLength(symbols) / 32;
}

function resolveFunction(source: &ByteBuffer, symbols: &ByteBuffer, module: i32, name: Token): i32 {
    let index = 0;
    const count = functionCount(&symbols);
    while (index < count) {
        const symbol = functionAt(&symbols, index);
        if (symbol.module == module && equalName(&source, name, symbol.name, symbol.length)) { return index; }
        index = index + 1;
    }
    return -1;
}

export function collectFunctions(source: &ByteBuffer, arena: &ByteBuffer, modules: &ByteBuffer, layouts: &ByteBuffer, symbols: &mut ByteBuffer, signature: &mut ByteBuffer): i32 {
    let entry = -1;
    let module = 0;
    while (module < moduleCount(&modules)) {
        const root = moduleAt(&modules, module).root;
        const declarations = newBuffer();
        reverseChildren(&arena, root, &mut declarations);
        let remaining = byteLength(declarations) / 4;
        while (remaining > 0) {
            remaining = remaining - 1;
            const index = readWord(&declarations, remaining * 4);
            const info = readNode(&arena, index);
            if (info.kind != 211 && info.kind != 216) {
                if (info.kind != 201 || info.children < 2) { return -2; }
                let start = nextToken(&source, info.start);
                const exported = start.kind == 212;
                if (exported) { start = nextToken(&source, start.end); }
                if (start.kind != 201) { return -2; }
                const name = nextToken(&source, start.end);
                if (resolveFunction(&source, &symbols, module, name) >= 0) { return -2; }
                const type = readNode(&arena, previous(&arena, index - 1));
                const result = knownType(&source, &layouts, module, type.start, type.end);
                if (result < 0 || ownerType(result) || borrowType(result)) { return -2; }
                const parameters = info.children - 2;
                const reversed = newBuffer();
                let param = previous(&arena, previous(&arena, index - 1));
                let p = 0;
                while (p < parameters) {
                    const type = readNode(&arena, param - 1);
                    const tag = knownType(&source, &layouts, module, type.start, type.end);
                    if (tag <= 0 || ownerType(tag)) { return -2; }
                    pushI32LE(reversed, tag);
                    param = previous(&arena, param);
                    p = p + 1;
                }
                const parameterStart = byteLength(signature);
                while (p > 0) {
                    p = p - 1;
                    pushI32LE(signature, readWord(&reversed, p * 4));
                }
                if (module == 0 && name.end - name.start == 4 && byteAt(source, name.start) == 109
                    && byteAt(source, name.start + 1) == 97 && byteAt(source, name.start + 2) == 105
                    && byteAt(source, name.start + 3) == 110) {
                    if (parameters != 0 || result != 2) { return -2; }
                    entry = functionCount(&symbols);
                }
                pushI32LE(symbols, index);
                pushI32LE(symbols, name.start);
                pushI32LE(symbols, name.end - name.start);
                pushI32LE(symbols, parameters);
                pushI32LE(symbols, result);
                pushI32LE(symbols, parameterStart);
                pushI32LE(symbols, module);
                if (exported) { pushI32LE(symbols, 1); } else { pushI32LE(symbols, 0); }
            }
        }
        module = module + 1;
    }
    return entry;
}

export function resolveImports(source: &ByteBuffer, arena: &ByteBuffer, functions: &ByteBuffer,
                               edges: &ByteBuffer, layouts: &ByteBuffer, resolved: &mut ByteBuffer): bool {
    let offset = 0;
    while (offset < byteLength(edges)) {
        const origin = readWord(&edges, offset);
        const target = readWord(&edges, offset + 4);
        const declaration = readWord(&edges, offset + 8);
        const names = readNode(&arena, declaration).children - 1;
        let i = declaration - names - 1;
        while (i < declaration - 1) {
            const node = readNode(&arena, i);
            const name = nextToken(&source, node.start);
            let id = -1;
            if (target >= 257) {
                const built = intrinsic(&source, name, target);
                if (built.operation < 0) { return false; }
                id = 1000000 + built.operation;
            } else {
                id = resolveFunction(&source, &functions, target, name);
                if (id >= 0 && !functionAt(&functions, id).exported) { id = -1; }
            }
            if (id < 0) {
                if (!exportsType(&source, &layouts, target, name.start, name.end)) { return false; }
            } else {
                if (resolveFunction(&source, &functions, origin, name) >= 0) { return false; }
                let prior = 0;
                while (prior < byteLength(resolved)) {
                    if (readWord(&resolved, prior) == origin
                        && equalName(&source, name, readWord(&resolved, prior + 4), readWord(&resolved, prior + 8))) {
                        return false;
                    }
                    prior = prior + 16;
                }
                pushI32LE(resolved, origin);
                pushI32LE(resolved, name.start);
                pushI32LE(resolved, name.end - name.start);
                pushI32LE(resolved, id);
            }
            i = i + 1;
        }
        offset = offset + 12;
    }
    return true;
}
