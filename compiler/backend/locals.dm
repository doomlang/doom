import { byteAt, byteLength, newBuffer, pushByte, pushI32LE } from "std/bytes";
import { SyntaxNode, readNode, readWord } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { entryBlock, i32Type, fold } from "../semantic/constant.dm";
import { mainHeader, span } from "./constant_bytecode.dm";

struct Emission {
    value: i32;
    registers: i32;
    instructions: i32;
}

function invalid(): Emission {
    return Emission { value: -1, registers: 0, instructions: 0 };
}

function emitted(value: i32, registers: i32, instructions: i32): Emission {
    return Emission { value: value, registers: registers, instructions: instructions };
}

function previous(arena: &ByteBuffer, last: i32): i32 {
    let count = 1;
    let index = last;
    while (count > 0) {
        const node = readNode(&arena, index);
        count = count - 1 + node.children;
        index = index - 1;
    }
    return index;
}

function equalName(source: &ByteBuffer, token: Token, start: i32, length: i32): bool {
    if (token.end - token.start != length) { return false; }
    let i = 0;
    while (i < length) {
        if (byteAt(source, token.start + i) != byteAt(source, start + i)) { return false; }
        i = i + 1;
    }
    return true;
}

function binding(source: &ByteBuffer, symbols: &ByteBuffer, token: Token): i32 {
    let offset = 0;
    while (offset < byteLength(symbols)) {
        if (equalName(&source, token, readWord(&symbols, offset), readWord(&symbols, offset + 4))) {
            return offset;
        }
        offset = offset + 16;
    }
    return -1;
}

function addBinding(symbols: &mut ByteBuffer, token: Token, register: i32, mutable: bool): void {
    pushI32LE(symbols, token.start);
    pushI32LE(symbols, token.end - token.start);
    pushI32LE(symbols, register);
    if (mutable) { pushI32LE(symbols, 1); } else { pushI32LE(symbols, 0); }
}

function copy(code: &mut ByteBuffer, node: SyntaxNode, dest: i32, source: i32): void {
    span(&mut code, node.start, node.end);
    pushByte(code, 1);
    pushI32LE(code, dest);
    pushI32LE(code, source);
}

function operator(kind: i32): i32 {
    if (kind == 443) { return 0; }
    if (kind == 445) { return 1; }
    if (kind == 442) { return 2; }
    if (kind == 447) { return 3; }
    if (kind == 437) { return 4; }
    return -1;
}

function expression(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer,
                    code: &mut ByteBuffer, index: i32, state: Emission, depth: i32): Emission {
    if (index < 0 || depth >= 64) { return invalid(); }
    const node = readNode(&arena, index);
    if (node.kind == 316) {
        return expression(&source, &arena, &symbols, &mut code, index - 1, state, depth + 1);
    }
    if (node.kind == 1) {
        const name = nextToken(&source, node.start);
        const symbol = binding(&source, &symbols, name);
        if (symbol < 0) { return invalid(); }
        copy(&mut code, node, state.registers, readWord(&symbols, symbol + 8));
        return emitted(state.registers, state.registers + 1, state.instructions + 1);
    }
    if (node.kind == 2 || node.kind == 320) {
        const constant = fold(&source, &arena, index, 0, false);
        if (constant.valid) {
            span(&mut code, node.start, node.end);
            pushByte(code, 0);
            pushI32LE(code, state.registers);
            pushByte(code, 2);
            pushI32LE(code, constant.value as i32);
            return emitted(state.registers, state.registers + 1, state.instructions + 1);
        }
        if (node.kind == 2) { return invalid(); }
        const operand = expression(&source, &arena, &symbols, &mut code, index - 1, state, depth + 1);
        if (operand.value < 0) { return invalid(); }
        span(&mut code, node.start, node.end);
        pushByte(code, 2);
        pushByte(code, 1);
        pushI32LE(code, operand.registers);
        pushI32LE(code, operand.value);
        return emitted(operand.registers, operand.registers + 1, operand.instructions + 1);
    }
    if (node.kind == 313) {
        const target = readNode(&arena, index - 1);
        if (!i32Type(&source, target.start, target.end)) { return invalid(); }
        return expression(&source, &arena, &symbols, &mut code, index - 2, state, depth + 1);
    }
    const op = operator(node.kind);
    if (node.kind != 461 && op < 0) { return invalid(); }
    const leftIndex = previous(&arena, index - 1);
    if (node.kind == 461) {
        const lhs = readNode(&arena, leftIndex);
        if (lhs.kind != 1) { return invalid(); }
        const symbol = binding(&source, &symbols, nextToken(&source, lhs.start));
        if (symbol < 0 || readWord(&symbols, symbol + 12) == 0) { return invalid(); }
        const right = expression(&source, &arena, &symbols, &mut code, index - 1, state, depth + 1);
        if (right.value < 0) { return invalid(); }
        copy(&mut code, node, readWord(&symbols, symbol + 8), right.value);
        return emitted(right.value, right.registers, right.instructions + 1);
    }
    const left = expression(&source, &arena, &symbols, &mut code, leftIndex, state, depth + 1);
    if (left.value < 0) { return invalid(); }
    const right = expression(&source, &arena, &symbols, &mut code, index - 1, left, depth + 1);
    if (right.value < 0) { return invalid(); }
    span(&mut code, node.start, node.end);
    pushByte(code, 3);
    pushByte(code, op);
    pushI32LE(code, right.registers);
    pushI32LE(code, left.value);
    pushI32LE(code, right.value);
    return emitted(right.registers, right.registers + 1, right.instructions + 1);
}

export function encodeLocals(source: &ByteBuffer, arena: &ByteBuffer, artifact: &mut ByteBuffer): bool {
    const bodyIndex = entryBlock(&source, &arena);
    if (bodyIndex < 0) { return false; }
    const body = readNode(&arena, bodyIndex);
    if (body.children < 2) { return false; }
    const statements = newBuffer();
    let nodeIndex = bodyIndex - 1;
    let count = 0;
    while (count < body.children) {
        pushI32LE(statements, nodeIndex);
        nodeIndex = previous(&arena, nodeIndex);
        count = count + 1;
    }

    const symbols = newBuffer();
    const code = newBuffer();
    let state = emitted(0, 0, 0);
    let returned = false;
    while (count > 0) {
        count = count - 1;
        const index = readWord(&statements, count * 4);
        const node = readNode(&arena, index);
        if (node.kind == 203 || node.kind == 204) {
            const keyword = nextToken(&source, node.start);
            const name = nextToken(&source, keyword.end);
            if (binding(&source, &symbols, name) >= 0) { return false; }
            if (node.children == 2) {
                const type = readNode(&arena, previous(&arena, index - 1));
                if (!i32Type(&source, type.start, type.end)) { return false; }
            }
            state = expression(&source, &arena, &symbols, &mut code, index - 1, state, 0);
            if (state.value < 0) { return false; }
            copy(&mut code, node, state.registers, state.value);
            addBinding(&mut symbols, name, state.registers, node.kind == 203);
            state = emitted(state.registers, state.registers + 1, state.instructions + 1);
        } else if (node.kind == 303 || (node.kind == 202 && node.children == 1 && count == 0)) {
            state = expression(&source, &arena, &symbols, &mut code, index - 1, state, 0);
            if (state.value < 0) { return false; }
            if (node.kind == 202) {
                span(&mut code, node.start, node.end);
                pushByte(code, 8);
                pushI32LE(code, state.value);
                state = emitted(state.value, state.registers, state.instructions + 1);
                returned = true;
            }
        } else {
            return false;
        }
    }
    if (!returned) { return false; }
    mainHeader(&mut artifact, state.registers, state.instructions);
    let index = 0;
    while (index < byteLength(code)) {
        pushByte(artifact, byteAt(code, index));
        index = index + 1;
    }
    return true;
}
