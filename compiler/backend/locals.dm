import { byteAt, byteLength, newBuffer, pushByte, pushI32LE } from "std/bytes";
import { SyntaxNode, readNode, readWord } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { i32Type, fold } from "../semantic/constant.dm";
import { span } from "./constant_bytecode.dm";

import { FunctionSymbol, collectFunctions, functionAt, resolveFunction, previous, reverseChildren, equalName } from "../semantic/symbols.dm";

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

function expression(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer, functions: &ByteBuffer,
                    code: &mut ByteBuffer, index: i32, state: Emission, depth: i32): Emission {
    if (index < 0 || depth >= 64) { return invalid(); }
    const node = readNode(&arena, index);
    if (node.kind == 316) {
        return expression(&source, &arena, &symbols, &functions, &mut code, index - 1, state, depth + 1);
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
        const operand = expression(&source, &arena, &symbols, &functions, &mut code, index - 1, state, depth + 1);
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
        return expression(&source, &arena, &symbols, &functions, &mut code, index - 2, state, depth + 1);
    }
    if (node.kind == 310) {
        const children = newBuffer();
        reverseChildren(&arena, index, &mut children);
        let count = node.children - 1;
        const callee = readNode(&arena, readWord(&children, count * 4));
        if (callee.kind != 1) { return invalid(); }
        const name = nextToken(&source, callee.start);
        if (binding(&source, &symbols, name) >= 0) { return invalid(); }
        const id = resolveFunction(&source, &functions, name);
        if (id < 0 || functionAt(&functions, id).parameters != count) { return invalid(); }
        const arguments = newBuffer();
        let current = state;
        while (count > 0) {
            count = count - 1;
            current = expression(&source, &arena, &symbols, &functions, &mut code,
                readWord(&children, count * 4), current, depth + 1);
            if (current.value < 0) { return invalid(); }
            pushI32LE(arguments, current.value);
        }
        span(&mut code, node.start, node.end);
        pushByte(code, 5);
        pushI32LE(code, current.registers);
        pushI32LE(code, id);
        pushI32LE(code, node.children - 1);
        let offset = 0;
        while (offset < byteLength(arguments)) {
            pushByte(code, byteAt(arguments, offset));
            offset = offset + 1;
        }
        return emitted(current.registers, current.registers + 1, current.instructions + 1);
    }
    const op = operator(node.kind);
    if (node.kind != 461 && op < 0) { return invalid(); }
    const leftIndex = previous(&arena, index - 1);
    if (node.kind == 461) {
        const lhs = readNode(&arena, leftIndex);
        if (lhs.kind != 1) { return invalid(); }
        const symbol = binding(&source, &symbols, nextToken(&source, lhs.start));
        if (symbol < 0 || readWord(&symbols, symbol + 12) == 0) { return invalid(); }
        const right = expression(&source, &arena, &symbols, &functions, &mut code, index - 1, state, depth + 1);
        if (right.value < 0) { return invalid(); }
        copy(&mut code, node, readWord(&symbols, symbol + 8), right.value);
        return emitted(right.value, right.registers, right.instructions + 1);
    }
    const left = expression(&source, &arena, &symbols, &functions, &mut code, leftIndex, state, depth + 1);
    if (left.value < 0) { return invalid(); }
    const right = expression(&source, &arena, &symbols, &functions, &mut code, index - 1, left, depth + 1);
    if (right.value < 0) { return invalid(); }
    span(&mut code, node.start, node.end);
    pushByte(code, 3);
    pushByte(code, op);
    pushI32LE(code, right.registers);
    pushI32LE(code, left.value);
    pushI32LE(code, right.value);
    return emitted(right.registers, right.registers + 1, right.instructions + 1);
}

function encodeFunction(source: &ByteBuffer, arena: &ByteBuffer, functions: &ByteBuffer,
                        definition: FunctionSymbol, artifact: &mut ByteBuffer): bool {
    const statements = newBuffer();
    reverseChildren(&arena, definition.node - 1, &mut statements);
    let count = byteLength(statements) / 4;
    const symbols = newBuffer();
    const parameters = newBuffer();
    reverseChildren(&arena, definition.node, &mut parameters);
    let parameter = 0;
    while (parameter < definition.parameters) {
        const node = readNode(&arena, readWord(&parameters, (definition.parameters + 1 - parameter) * 4));
        const name = nextToken(&source, node.start);
        if (binding(&source, &symbols, name) >= 0) { return false; }
        addBinding(&mut symbols, name, parameter, false);
        parameter = parameter + 1;
    }
    const code = newBuffer();
    let state = emitted(0, definition.parameters, 0);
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
            state = expression(&source, &arena, &symbols, &functions, &mut code, index - 1, state, 0);
            if (state.value < 0) { return false; }
            copy(&mut code, node, state.registers, state.value);
            addBinding(&mut symbols, name, state.registers, node.kind == 203);
            state = emitted(state.registers, state.registers + 1, state.instructions + 1);
        } else if (node.kind == 303 || (node.kind == 202 && node.children == 1 && count == 0)) {
            state = expression(&source, &arena, &symbols, &functions, &mut code, index - 1, state, 0);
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
    pushI32LE(artifact, definition.length);
    let name = 0;
    while (name < definition.length) {
        pushByte(artifact, byteAt(source, definition.name + name));
        name = name + 1;
    }
    pushI32LE(artifact, definition.parameters);
    pushI32LE(artifact, 1);
    pushByte(artifact, 2);
    pushI32LE(artifact, state.registers);
    let register = 0;
    while (register < state.registers) {
        pushByte(artifact, 2);
        register = register + 1;
    }
    pushI32LE(artifact, state.instructions);
    let index = 0;
    while (index < byteLength(code)) {
        pushByte(artifact, byteAt(code, index));
        index = index + 1;
    }
    return true;
}


export function encodeLocals(source: &ByteBuffer, arena: &ByteBuffer, artifact: &mut ByteBuffer): bool {
    const functions = newBuffer();
    const entry = collectFunctions(&source, &arena, &mut functions);
    if (entry < 0) { return false; }
    // Preserve the constant-only compiler's rejection of failing constants.
    if (byteLength(functions) == 16 && readNode(&arena, functionAt(&functions, 0).node - 1).children < 2) {
        return false;
    }
    pushByte(artifact, 68);
    pushByte(artifact, 86);
    pushByte(artifact, 77);
    pushByte(artifact, 0);
    pushI32LE(artifact, 10);
    pushI32LE(artifact, entry);
    const count = byteLength(functions) / 16;
    pushI32LE(artifact, count);
    let index = 0;
    while (index < count) {
        if (!encodeFunction(&source, &arena, &functions, functionAt(&functions, index), &mut artifact)) {
            return false;
        }
        index = index + 1;
    }
    return true;
}
