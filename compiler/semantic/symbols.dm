import { byteAt, byteLength, pushByte, pushI32LE, setI32LE, newBuffer } from "std/bytes";
import { readNode, readWord, previous } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { intrinsic } from "./intrinsics.dm";
import { moduleAt, moduleCount } from "../frontend/modules.dm";
import { knownType, exportsType, ownerType, borrowType, byteBufferName } from "./types.dm";

export struct FunctionSymbol {
    node: i32;
    name: i32;
    length: i32;
    parameters: i32;
    result: i32;
    parameterStart: i32;
    module: i32;
    exported: bool;
    typeName: i32;
    typeLength: i32;
    replacement: i32;
    bytecode: i32;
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
    const offset = 8 + index * 48;
    return FunctionSymbol {
        node: readWord(&symbols, offset), name: readWord(&symbols, offset + 4),
        length: readWord(&symbols, offset + 8), parameters: readWord(&symbols, offset + 12),
        result: readWord(&symbols, offset + 16), parameterStart: readWord(&symbols, offset + 20),
        module: readWord(&symbols, offset + 24), exported: readWord(&symbols, offset + 28) != 0,
        typeName: readWord(&symbols, offset + 32), typeLength: readWord(&symbols, offset + 36),
        replacement: readWord(&symbols, offset + 40), bytecode: readWord(&symbols, offset + 44),
    };
}

export function functionCount(symbols: &ByteBuffer): i32 {
    return (byteLength(symbols) - 8) / 48;
}

export function isTemplate(symbol: FunctionSymbol): bool {
    return symbol.typeLength > 0 && symbol.replacement == 0;
}

export function codeCount(symbols: &ByteBuffer): i32 {
    return readWord(&symbols, 0);
}

function appendFunction(symbols: &mut ByteBuffer, symbol: FunctionSymbol): void {
    pushI32LE(symbols, symbol.node);
    pushI32LE(symbols, symbol.name);
    pushI32LE(symbols, symbol.length);
    pushI32LE(symbols, symbol.parameters);
    pushI32LE(symbols, symbol.result);
    pushI32LE(symbols, symbol.parameterStart);
    pushI32LE(symbols, symbol.module);
    if (symbol.exported) { pushI32LE(symbols, 1); } else { pushI32LE(symbols, 0); }
    pushI32LE(symbols, symbol.typeName);
    pushI32LE(symbols, symbol.typeLength);
    pushI32LE(symbols, symbol.replacement);
    pushI32LE(symbols, symbol.bytecode);
}

export function typeInFunction(source: &ByteBuffer, layouts: &ByteBuffer, module: i32,
                               name: i32, length: i32, replacement: i32, start: i32, end: i32): i32 {
    if (length > 0 && equalName(&source, Token { kind: 1, start: start, end: end }, name, length)) {
        return replacement;
    }
    return knownType(&source, &layouts, module, start, end);
}

export function genericArgument(type: i32): bool {
    return type > 0 && type < 2000000;
}

// Template signatures use a tag outside the set of concrete scalar, struct,
// and resource types. Instances store the substituted tags directly.
export function substitutedType(type: i32, argument: i32): i32 {
    if (type == 3000000) { return argument; }
    return type;
}

export function specialize(symbols: &mut ByteBuffer, signatures: &mut ByteBuffer, id: i32, type: i32): i32 {
    const template = functionAt(&symbols, id);
    if (!isTemplate(template) || !genericArgument(type)) { return -1; }
    const count = functionCount(&symbols);
    const instances = readWord(&symbols, 4);
    let index = count - instances;
    while (index < count) {
        const instance = functionAt(&symbols, index);
        if (instance.node == template.node && instance.replacement == type) { return index; }
        index = index + 1;
    }
    if (instances >= 1024 || byteLength(symbols) > 1048576 - 48 ||
        byteLength(signatures) + template.parameters * 4 > 1048576) { return -1; }
    const parameterStart = byteLength(signatures);
    let parameter = 0;
    while (parameter < template.parameters) {
        const tag = readWord(&signatures, template.parameterStart + parameter * 4);
        pushI32LE(signatures, substitutedType(tag, type));
        parameter = parameter + 1;
    }
    const code = codeCount(&symbols);
    appendFunction(&mut symbols, FunctionSymbol {
        node: template.node, name: template.name, length: template.length, parameters: template.parameters,
        result: substitutedType(template.result, type), parameterStart: parameterStart, module: template.module,
        exported: false, typeName: template.typeName, typeLength: template.typeLength, replacement: type,
        bytecode: code,
    });
    setI32LE(symbols, 0, code + 1);
    setI32LE(symbols, 4, instances + 1);
    return count;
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
    pushI32LE(symbols, 0); // Executable definitions.
    pushI32LE(symbols, 0); // Instances appended after all declarations.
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
                const afterName = nextToken(&source, name.end);
                let typeName = 0;
                let typeLength = 0;
                let parameters = info.children - 2;
                if (afterName.kind == 60) {
                    const parameter = nextToken(&source, afterName.end);
                    typeName = parameter.start;
                    typeLength = parameter.end - parameter.start;
                    if (knownType(&source, &layouts, module, parameter.start, parameter.end) >= 0 ||
                        byteBufferName(&source, parameter.start, parameter.end)) { return -2; }
                    parameters = parameters - 1;
                }
                const type = readNode(&arena, previous(&arena, index - 1));
                const result = typeInFunction(&source, &layouts, module, typeName, typeLength, 3000000, type.start, type.end);
                if (result < 0 || ownerType(result) || borrowType(result)) { return -2; }
                const reversed = newBuffer();
                let param = previous(&arena, previous(&arena, index - 1));
                let p = 0;
                while (p < parameters) {
                    const type = readNode(&arena, param - 1);
                    const tag = typeInFunction(&source, &layouts, module, typeName, typeLength, 3000000, type.start, type.end);
                    if (tag <= 0 || ownerType(tag) || (typeLength > 0 && borrowType(tag))) { return -2; }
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
                    if (parameters != 0 || result != 2 || typeLength > 0) { return -2; }
                    entry = codeCount(&symbols);
                }
                const code = codeCount(&symbols);
                appendFunction(&mut symbols, FunctionSymbol {
                    node: index, name: name.start, length: name.end - name.start, parameters: parameters,
                    result: result, parameterStart: parameterStart, module: module, exported: exported,
                    typeName: typeName, typeLength: typeLength, replacement: 0, bytecode: code,
                });
                if (typeLength == 0) { setI32LE(symbols, 0, code + 1); }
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
