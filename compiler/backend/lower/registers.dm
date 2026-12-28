import { byteAt, byteLength, pushByte, pushI32LE } from "std/bytes";
import { SyntaxNode, readNode, readWord } from "../../frontend/arena.dm";
import { Token, nextToken } from "../../frontend/tokens.dm";
import { typeWidth, fieldType } from "../../semantic/types.dm";
import { span } from "../constant_bytecode.dm";
import { equalName } from "../../semantic/symbols.dm";

export struct Emission {
    value: i32;
    type: i32;
    instructions: i32;
}

export function invalid(): Emission {
    return Emission { value: -1, type: -1, instructions: 0 };
}

export function emitted(value: i32, type: i32, instructions: i32): Emission {
    return Emission { value: value, type: type, instructions: instructions };
}

export function allocate(registers: &mut ByteBuffer, type: i32): i32 {
    const register = byteLength(registers);
    pushByte(registers, type);
    return register;
}

export function binding(source: &ByteBuffer, symbols: &ByteBuffer, token: Token): i32 {
    let offset = byteLength(symbols);
    while (offset > 20) {
        offset = offset - 20;
        if (equalName(&source, token, readWord(&symbols, offset), readWord(&symbols, offset + 4))) {
            return offset;
        }
    }
    return -1;
}

export function addBinding(symbols: &mut ByteBuffer, token: Token, register: i32, type: i32, mutable: bool): void {
    pushI32LE(symbols, token.start);
    pushI32LE(symbols, token.end - token.start);
    pushI32LE(symbols, register);
    pushI32LE(symbols, type);
    if (mutable) { pushI32LE(symbols, 1); } else { pushI32LE(symbols, 0); }
}

export function copy(code: &mut ByteBuffer, node: SyntaxNode, dest: i32, source: i32): void {
    span(&mut code, node.start, node.end);
    pushByte(code, 1);
    pushI32LE(code, dest);
    pushI32LE(code, source);
}

function word(code: &mut ByteBuffer, value: i64): void {
    let high = value / 4294967296;
    let low = value % 4294967296;
    if (low < 0) { low = low + 4294967296; high = high - 1; }
    if (low > 2147483647) { low = low - 4294967296; }
    pushI32LE(code, low as i32);
    pushI32LE(code, high as i32);
}

export function load(code: &mut ByteBuffer, registers: &mut ByteBuffer, node: SyntaxNode, type: i32, value: i64): i32 {
    const dest = allocate(&mut registers, type);
    span(&mut code, node.start, node.end);
    pushByte(code, 0);
    pushI32LE(code, dest);
    pushByte(code, type);
    if (type == 1) { pushByte(code, value as i32); }
    else if (type == 2) { pushI32LE(code, value as i32); }
    else { word(&mut code, value); }
    return dest;
}

export function allocateValue(registers: &mut ByteBuffer, layouts: &ByteBuffer, type: i32): i32 {
    const start = byteLength(registers);
    let offset = 0;
    while (offset < typeWidth(&layouts, type)) {
        pushByte(registers, fieldType(&layouts, type, offset));
        offset = offset + 1;
    }
    return start;
}

export function copyValue(code: &mut ByteBuffer, layouts: &ByteBuffer, node: SyntaxNode,
                   type: i32, dest: i32, input: i32): i32 {
    const width = typeWidth(&layouts, type);
    let offset = 0;
    while (offset < width) {
        copy(&mut code, node, dest + offset, input + offset);
        offset = offset + 1;
    }
    return width;
}

export function branch(code: &mut ByteBuffer, node: SyntaxNode, test: i32, when: bool): i32 {
    span(&mut code, node.start, node.end);
    pushByte(code, 6);
    if (when) { pushByte(code, 1); } else { pushByte(code, 0); }
    pushI32LE(code, test);
    const patch = byteLength(code);
    pushI32LE(code, 0);
    return patch;
}

export function jump(code: &mut ByteBuffer, node: SyntaxNode, target: i32): i32 {
    span(&mut code, node.start, node.end);
    pushByte(code, 7);
    const patch = byteLength(code);
    pushI32LE(code, target);
    return patch;
}

export function operator(kind: i32): i32 {
    if (kind == 443) { return 0; }
    if (kind == 445) { return 1; }
    if (kind == 442) { return 2; }
    if (kind == 447) { return 3; }
    if (kind == 437) { return 4; }
    if (kind == 528) { return 6; }
    if (kind == 529) { return 7; }
    if (kind == 460) { return 8; }
    if (kind == 530) { return 9; }
    if (kind == 462) { return 10; }
    if (kind == 531) { return 11; }
    return -1;
}

export function resource(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer, index: i32): Emission {
    const node = readNode(&arena, index);
    if (node.kind != 1) { return invalid(); }
    const slot = binding(&source, &symbols, nextToken(&source, node.start));
    if (slot < 0 || readWord(&symbols, slot + 16) >= 2) { return invalid(); }
    return emitted(readWord(&symbols, slot + 8), readWord(&symbols, slot + 12), 0);
}

// Local arrays and their views use a scalar register range. No range is
// copied, passed, returned, or assigned as a first-class value.
export function sequenceLength(type: i32): i32 {
    if (type <= 3000000 || type > 3001024) { return 0; }
    return type - 3000000;
}

export function sequenceBinding(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer, root: i32): Emission {
    let index = root;
    while (readNode(&arena, index).kind == 316) { index = index - 1; }
    const local = resource(&source, &arena, &symbols, index);
    if (sequenceLength(local.type) == 0) { return invalid(); }
    return local;
}

export function lengthName(source: &ByteBuffer, name: SyntaxNode): bool {
    const start = name.start;
    return name.end - start == 6 && byteAt(source, start) == 108
        && byteAt(source, start + 1) == 101 && byteAt(source, start + 2) == 110
        && byteAt(source, start + 3) == 103 && byteAt(source, start + 4) == 116
        && byteAt(source, start + 5) == 104;
}

export function appendBytes(input: &ByteBuffer, output: &mut ByteBuffer): void {
    let offset = 0;
    const length = byteLength(input);
    while (offset < length) {
        pushByte(output, byteAt(input, offset));
        offset = offset + 1;
    }
}
