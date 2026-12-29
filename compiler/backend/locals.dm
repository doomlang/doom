import { byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE } from "std/bytes";
import { readNode, readWord } from "../frontend/arena.dm";
import { nextToken } from "../frontend/tokens.dm";
import { typeWidth, fieldType, collectLayouts } from "../semantic/types.dm";
import { appendI32 } from "std/num";
import { span, bytecodeVersion } from "./constant_bytecode.dm";
import { FunctionSymbol, collectFunctions, functionAt, functionCount, declarationCount, declaringModule, resolveImports, reverseChildren, isTemplate, codeCount } from "../semantic/symbols.dm";
import { binding, addBinding, allocateValue, appendBytes } from "./lower/registers.dm";
import { LoopContext, block } from "./lower/statements.dm";

function addCallable(symbols: &mut ByteBuffer, start: i32, length: i32, id: i32): void {
    pushI32LE(symbols, start);
    pushI32LE(symbols, length);
    pushI32LE(symbols, id);
    pushI32LE(symbols, 0);
    pushI32LE(symbols, 2);
}

function visibleFunctions(module: i32, functions: &ByteBuffer, imports: &ByteBuffer, symbols: &mut ByteBuffer): void {
    let index = 0;
    const count = declarationCount(&functions);
    while (index < count) {
        if (declaringModule(&functions, index) == module) {
            const name = functionAt(&functions, index);
            addCallable(&mut symbols, name.name, name.length, index);
        }
        index = index + 1;
    }
    let offset = 0;
    while (offset < byteLength(imports)) {
        if (readWord(&imports, offset) == module) {
            addCallable(&mut symbols, readWord(&imports, offset + 4), readWord(&imports, offset + 8),
                readWord(&imports, offset + 12));
        }
        offset = offset + 16;
    }
}

function encodeFunction(source: &ByteBuffer, arena: &ByteBuffer, functions: &mut ByteBuffer,
                        signatures: &mut ByteBuffer, layouts: &ByteBuffer, imports: &ByteBuffer,
                        definition: FunctionSymbol, artifact: &mut ByteBuffer, native: bool): i32 {
    const symbols = newBuffer();
    pushI32LE(symbols, definition.module);
    pushI32LE(symbols, definition.typeName);
    pushI32LE(symbols, definition.typeLength);
    pushI32LE(symbols, definition.replacement);
    if (definition.unsafeBody) { pushI32LE(symbols, 1); } else { pushI32LE(symbols, 0); }
    visibleFunctions(definition.module, &functions, &imports, &mut symbols);
    const floor = byteLength(symbols);
    const registers = newBuffer();
    const parameters = newBuffer();
    reverseChildren(&arena, definition.node, &mut parameters);
    let parameter = 0;
    let firstParam = definition.parameters + 1;
    if (definition.abi == 1) { firstParam = firstParam - 1; }
    while (parameter < definition.parameters) {
        const node = readNode(&arena, readWord(&parameters, (firstParam - parameter) * 4));
        const name = nextToken(&source, node.start);
        if (binding(&source, &symbols, name) >= floor) { return -1; }
        const type = readWord(&signatures, definition.parameterStart + parameter * 4);
        addBinding(&mut symbols, name, allocateValue(&mut registers, &layouts, type), type, false);
        parameter = parameter + 1;
    }
    const paramRegisters = byteLength(registers);
    const code = newBuffer();
    let instructions = 0;
    if (definition.abi != 1) {
        const exits = newBuffer();
        const noLoop = LoopContext { header: 0, floor: -1 };
        const lowered = block(&source, &arena, &mut functions, &mut signatures, &layouts, &mut symbols, &mut code, &mut registers,
            definition.node - 1, 0, definition.result, floor, 0, noLoop, &mut exits);
        if (lowered.instructions < 0) { return -1; }
        instructions = lowered.instructions;
        if (lowered.fallsThrough) {
            if (definition.result != 0) { return -1; }
            const body = readNode(&arena, definition.node - 1);
            span(&mut code, body.start, body.end);
            pushByte(code, 8);
            pushI32LE(code, -1);
            instructions = instructions + 1;
        }
    }
    const results = typeWidth(&layouts, definition.result);
    let nameLength = definition.length;
    if (definition.replacement > 0) {
        nameLength = nameLength + 2; // The specialization separator.
        let replacement = definition.replacement;
        while (replacement > 0) {
            nameLength = nameLength + 1;
            replacement = replacement / 10;
        }
    }
    let recordSize = 20 + nameLength + results + byteLength(registers) + byteLength(code);
    if (native) { recordSize = recordSize + 1; }
    if (recordSize > 1048576 - byteLength(artifact)) { return -2; }

    pushI32LE(artifact, nameLength);
    let name = 0;
    while (name < definition.length) {
        pushByte(artifact, byteAt(source, definition.name + name));
        name = name + 1;
    }
    if (definition.replacement > 0) {
        pushByte(artifact, 95);
        pushByte(artifact, 95);
        if (!appendI32(definition.replacement, &mut artifact)) { return -1; }
    }
    if (native) { pushByte(artifact, definition.abi); }
    pushI32LE(artifact, paramRegisters);
    pushI32LE(artifact, results);
    let resultIndex = 0;
    while (resultIndex < results) {
        pushByte(artifact, fieldType(&layouts, definition.result, resultIndex));
        resultIndex = resultIndex + 1;
    }
    pushI32LE(artifact, byteLength(registers));
    appendBytes(&registers, &mut artifact);
    pushI32LE(artifact, instructions);
    appendBytes(&code, &mut artifact);
    return 0;
}

export struct EncodingResult {
    valid: bool;
    module: i32;
    offset: i32;
    requiresNative: bool;
    exceedsArtifact: bool;
}

export function encodeLocals(source: &ByteBuffer, arena: &ByteBuffer, modules: &ByteBuffer,
                             edges: &ByteBuffer, artifact: &mut ByteBuffer, native: bool): EncodingResult {
    const functions = newBuffer();
    const signatures = newBuffer();
    const imports = newBuffer();
    const layouts = newBuffer();
    const invalidProject = EncodingResult {
        valid: false, module: -1, offset: 0, requiresNative: false, exceedsArtifact: false,
    };
    if (!collectLayouts(&source, &arena, &modules, &edges, &mut layouts)) { return invalidProject; }
    const entry = collectFunctions(&source, &arena, &modules, &layouts, &mut functions, &mut signatures);
    if (entry < -1 || !resolveImports(&source, &arena, &functions, &edges, &layouts, &mut imports)) {
        return invalidProject;
    }
    pushByte(artifact, 68);
    if (native) {
        pushByte(artifact, 76);
        pushByte(artifact, 73);
    } else {
        pushByte(artifact, 86);
        pushByte(artifact, 77);
    }
    pushByte(artifact, 0);
    pushI32LE(artifact, bytecodeVersion());
    pushI32LE(artifact, entry);
    pushI32LE(artifact, 0);
    let index = 0;
    while (index < functionCount(&functions)) {
        const definition = functionAt(&functions, index);
        if (!native && definition.abi == 1) {
            return EncodingResult {
                valid: false, module: definition.module, offset: definition.name, requiresNative: true, exceedsArtifact: false,
            };
        }
        if (!isTemplate(definition)) {
            const status = encodeFunction(&source, &arena, &mut functions, &mut signatures, &layouts, &imports,
                definition, &mut artifact, native);
            if (status < 0) {
                return EncodingResult {
                    valid: false, module: definition.module, offset: definition.name,
                    requiresNative: false, exceedsArtifact: status == -2,
                };
            }
        }
        index = index + 1;
    }
    setI32LE(artifact, 12, codeCount(&functions));
    return EncodingResult { valid: true, module: -1, offset: 0, requiresNative: false, exceedsArtifact: false };
}
