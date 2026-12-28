import { byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE, truncateBytes } from "std/bytes";
import { SyntaxNode, readNode, readWord, previous, ungroup } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { integer, scalarType, literal, typeWidth, fieldType, fieldIndex, collectLayouts, aggregate, ownerType, bufferType, writableBuffer, borrowType } from "../semantic/types.dm";
import { appendI32 } from "std/num";
import { span, bytecodeVersion } from "./constant_bytecode.dm";
import { FunctionSymbol, collectFunctions, functionAt, functionCount, declarationCount, declaringModule, resolveImports, reverseChildren, equalName, isTemplate, codeCount, specialize, typeInFunction, substitutedType, genericArgument } from "../semantic/symbols.dm";

struct Emission {
    value: i32;
    type: i32;
    instructions: i32;
}

function invalid(): Emission {
    return Emission { value: -1, type: -1, instructions: 0 };
}

function emitted(value: i32, type: i32, instructions: i32): Emission {
    return Emission { value: value, type: type, instructions: instructions };
}

function allocate(registers: &mut ByteBuffer, type: i32): i32 {
    const register = byteLength(registers);
    pushByte(registers, type);
    return register;
}

function binding(source: &ByteBuffer, symbols: &ByteBuffer, token: Token): i32 {
    let offset = byteLength(symbols);
    while (offset > 20) {
        offset = offset - 20;
        if (equalName(&source, token, readWord(&symbols, offset), readWord(&symbols, offset + 4))) {
            return offset;
        }
    }
    return -1;
}

function addBinding(symbols: &mut ByteBuffer, token: Token, register: i32, type: i32, mutable: bool): void {
    pushI32LE(symbols, token.start);
    pushI32LE(symbols, token.end - token.start);
    pushI32LE(symbols, register);
    pushI32LE(symbols, type);
    if (mutable) { pushI32LE(symbols, 1); } else { pushI32LE(symbols, 0); }
}

function copy(code: &mut ByteBuffer, node: SyntaxNode, dest: i32, source: i32): void {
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

function load(code: &mut ByteBuffer, registers: &mut ByteBuffer, node: SyntaxNode, type: i32, value: i64): i32 {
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

function allocateValue(registers: &mut ByteBuffer, layouts: &ByteBuffer, type: i32): i32 {
    const start = byteLength(registers);
    let offset = 0;
    while (offset < typeWidth(&layouts, type)) {
        pushByte(registers, fieldType(&layouts, type, offset));
        offset = offset + 1;
    }
    return start;
}

function copyValue(code: &mut ByteBuffer, layouts: &ByteBuffer, node: SyntaxNode,
                   type: i32, dest: i32, input: i32): i32 {
    const width = typeWidth(&layouts, type);
    let offset = 0;
    while (offset < width) {
        copy(&mut code, node, dest + offset, input + offset);
        offset = offset + 1;
    }
    return width;
}

function branch(code: &mut ByteBuffer, node: SyntaxNode, test: i32, when: bool): i32 {
    span(&mut code, node.start, node.end);
    pushByte(code, 6);
    if (when) { pushByte(code, 1); } else { pushByte(code, 0); }
    pushI32LE(code, test);
    const patch = byteLength(code);
    pushI32LE(code, 0);
    return patch;
}

function jump(code: &mut ByteBuffer, node: SyntaxNode, target: i32): i32 {
    span(&mut code, node.start, node.end);
    pushByte(code, 7);
    const patch = byteLength(code);
    pushI32LE(code, target);
    return patch;
}

function operator(kind: i32): i32 {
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

function resource(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer, index: i32): Emission {
    const node = readNode(&arena, index);
    if (node.kind != 1) { return invalid(); }
    const slot = binding(&source, &symbols, nextToken(&source, node.start));
    if (slot < 0 || readWord(&symbols, slot + 16) >= 2) { return invalid(); }
    return emitted(readWord(&symbols, slot + 8), readWord(&symbols, slot + 12), 0);
}

// Local arrays and their views use a scalar register range. No range is
// copied, passed, returned, or assigned as a first-class value.
function sequenceLength(type: i32): i32 {
    if (type <= 3000000 || type > 3001024) { return 0; }
    return type - 3000000;
}

function sequenceBinding(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer, root: i32): Emission {
    let index = root;
    while (readNode(&arena, index).kind == 316) { index = index - 1; }
    const local = resource(&source, &arena, &symbols, index);
    if (sequenceLength(local.type) == 0) { return invalid(); }
    return local;
}

function lengthName(source: &ByteBuffer, name: SyntaxNode): bool {
    const start = name.start;
    return name.end - start == 6 && byteAt(source, start) == 108
        && byteAt(source, start + 1) == 101 && byteAt(source, start + 2) == 110
        && byteAt(source, start + 3) == 103 && byteAt(source, start + 4) == 116
        && byteAt(source, start + 5) == 104;
}

function intrinsicResult(op: i32): i32 {
    if (op == 51) { return 2; }
    if (op >= 50 && op <= 55) { return 2000005; }
    if (op == 15 || op == 19 || op == 25) { return 2000002; }
    if (op == 40 || op == 41) { return 2000001; }
    if (op == 38 || op == 39) { return 2000006; }
    if (op >= 42 && op <= 44) { return 2; }
    if (op == 12 || op == 17 || op == 18 || op == 22 || op == 26 || op == 30 || op == 31 || op == 32 || op == 33 || op == 34 || op == 35 || op == 36 || op == 37) { return 2; }
    return 0;
}

function simdCall(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer,
                  functions: &mut ByteBuffer, signatures: &mut ByteBuffer, layouts: &ByteBuffer,
                  code: &mut ByteBuffer, registers: &mut ByteBuffer, children: &ByteBuffer,
                  node: SyntaxNode, op: i32, count: i32, depth: i32): Emission {
    const type = intrinsicResult(op);
    if (op == 50) {
        if (node.children != 5) { return invalid(); }
        const dest = allocateValue(&mut registers, &layouts, type);
        let lane = 0;
        let current = count;
        while (lane < 4) {
            const value = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
                &mut code, &mut registers, readWord(&children, (3 - lane) * 4), current, 2, depth + 1);
            if (value.value < 0 || value.type != 2) { return invalid(); }
            copy(&mut code, node, dest + lane, value.value);
            current = value.instructions + 1;
            lane = lane + 1;
        }
        return emitted(dest, type, current);
    }
    if (node.children != 3) { return invalid(); }
    const lhs = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
        &mut code, &mut registers, readWord(&children, 4), count, 2000005, depth + 1);
    if (lhs.value < 0 || lhs.type != 2000005) { return invalid(); }
    let rightType = 2000005;
    if (op == 51) { rightType = 2; }
    const rhs = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
        &mut code, &mut registers, readWord(&children, 0), lhs.instructions, rightType, depth + 1);
    if (rhs.value < 0 || rhs.type != rightType) { return invalid(); }
    const dest = allocateValue(&mut registers, &layouts, type);
    span(&mut code, node.start, node.end);
    if (op == 51) {
        pushByte(code, 9);
        pushI32LE(code, dest);
        pushI32LE(code, lhs.value);
        pushI32LE(code, 4);
    } else {
        pushByte(code, 28);
        pushByte(code, op - 52);
        pushI32LE(code, dest);
        pushI32LE(code, lhs.value);
    }
    pushI32LE(code, rhs.value);
    return emitted(dest, type, rhs.instructions + 1);
}

function intrinsicCall(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer,
                       functions: &mut ByteBuffer, signatures: &mut ByteBuffer, layouts: &ByteBuffer,
                       code: &mut ByteBuffer, registers: &mut ByteBuffer, children: &ByteBuffer,
                       node: SyntaxNode, op: i32, count: i32, depth: i32): Emission {
    if (op >= 50 && op <= 55) {
        return simdCall(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
            &mut code, &mut registers, &children, node, op, count, depth);
    }
    let parameters = 1;
    if (op == 15 || op == 26) { parameters = 0; }
    if (op == 13 || op == 16 || op == 17 || op == 21 || op == 22 || op == 24 || op == 31 || op == 32 || op == 33 || op == 34 || op == 35 || op == 36) { parameters = 2; }
    if (op == 23 || op == 30 || op == 43) { parameters = 3; }
    if (op == 44) { parameters = 4; }
    if (node.children != parameters + 1) { return invalid(); }
    if (op == 27) {
        const literal = readNode(&arena, readWord(&children, 0));
        if (literal.kind != 3 || literal.end - literal.start - 2 > 4096) { return invalid(); }
        span(&mut code, node.start, node.end);
        pushByte(code, 27);
        pushI32LE(code, literal.end - literal.start - 2);
        let i = literal.start + 1;
        while (i < literal.end - 1) {
            pushByte(code, byteAt(source, i));
            i = i + 1;
        }
        return emitted(-2, 0, count + 1);
    }
    let current = count;
    const operands = newBuffer();
    let remaining = parameters;
    let literalPath = -1;
    while (remaining > 0) {
        remaining = remaining - 1;
        const index = readWord(&children, remaining * 4);
        const first = remaining == parameters - 1;
        if (first && (op == 40 || op == 41) && readNode(&arena, index).kind == 3) {
            literalPath = index;
        } else if (op == 44 && remaining == 2) {
            const input = resource(&source, &arena, &symbols, index);
            if (input.value < 0 || !bufferType(input.type)) { return invalid(); }
            pushI32LE(operands, input.value);
        } else if (!first && remaining == 0 && (op == 43 || op == 30 || op == 31 || op == 32 || op == 33 || op == 34 || op == 35 || op == 36)) {
            const handle = resource(&source, &arena, &symbols, index);
            if (handle.value < 0 || !bufferType(handle.type)) { return invalid(); }
            if (op != 31 && op != 36 && (!writableBuffer(handle.type) || handle.value == readWord(&operands, 0))) {
                return invalid();
            }
            pushI32LE(operands, handle.value);
        } else if (first && op != 19) {
            const handle = resource(&source, &arena, &symbols, index);
            if (handle.value < 0) { return invalid(); }
            if (op == 12 || op == 13) {
                if (handle.type != 2000001) { return invalid(); }
            } else if (op >= 42 && op <= 44) {
                if (handle.type != 2000006) { return invalid(); }
            } else if (op == 16 || op == 21 || op == 23 || op == 24) {
                if (!writableBuffer(handle.type)) { return invalid(); }
            } else if (!bufferType(handle.type)) { return invalid(); }
            pushI32LE(operands, handle.value);
        } else {
            const argument = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
                index, current, 2, depth + 1);
            if (argument.value < 0 || argument.type != 2) { return invalid(); }
            pushI32LE(operands, argument.value);
            current = argument.instructions;
        }
    }
    const type = intrinsicResult(op);
    let dest = -2;
    if (type != 0) { dest = allocateValue(&mut registers, &layouts, type); }
    span(&mut code, node.start, node.end);
    if (op == 40 || op == 41) {
        if (literalPath >= 0) { pushByte(code, 10); } else { pushByte(code, 20); }
        if (op == 41) { pushByte(code, 1); } else { pushByte(code, 0); }
        pushI32LE(code, dest);
        if (literalPath >= 0) {
            const path = readNode(&arena, literalPath);
            const length = path.end - path.start - 2;
            if (length <= 0 || length > 4096) { return invalid(); }
            pushI32LE(code, length);
            let i = path.start + 1;
            while (i < path.end - 1) {
                pushByte(code, byteAt(source, i));
                i = i + 1;
            }
        } else {
            appendBytes(&operands, &mut code);
        }
    } else {
        pushByte(code, op);
        if (dest != -2) { pushI32LE(code, dest); }
        appendBytes(&operands, &mut code);
    }
    return emitted(dest, type, current + 1);
}

function contextType(source: &ByteBuffer, layouts: &ByteBuffer, symbols: &ByteBuffer,
                     start: i32, end: i32): i32 {
    return typeInFunction(&source, &layouts, readWord(&symbols, 0), readWord(&symbols, 4),
        readWord(&symbols, 8), readWord(&symbols, 12), start, end);
}

function hint(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer, functions: &ByteBuffer, layouts: &ByteBuffer,
              index: i32, depth: i32): i32 {
    if (index < 0 || depth >= 64) { return -1; }
    const node = readNode(&arena, index);
    if (node.kind == 209 || node.kind == 210 || node.kind == 321) { return 1; }
    if (node.kind == 1) {
        const slot = binding(&source, &symbols, nextToken(&source, node.start));
        if (slot < 0) { return -1; }
        if (readWord(&symbols, slot + 16) == 2) { return -1; }
        return readWord(&symbols, slot + 12);
    }
    if (node.kind == 315) {
        const name = nextToken(&source, node.start);
        return contextType(&source, &layouts, &symbols, name.start, name.end);
    }
    if (node.kind == 311) { return 2; }
    if (node.kind == 312) {
        const name = readNode(&arena, index - 1);
        const type = hint(&source, &arena, &symbols, &functions, &layouts, index - 2, depth + 1);
        if (sequenceLength(type) > 0 && lengthName(&source, name)) { return 2; }
        const field = fieldIndex(&source, &layouts, type, nextToken(&source, name.start));
        if (field >= 0) { return fieldType(&layouts, type, field); }
        return -1;
    }
    if (node.kind == 313) {
        const type = readNode(&arena, index - 1);
        return contextType(&source, &layouts, &symbols, type.start, type.end);
    }
    if (node.kind == 316 || node.kind == 320) {
        return hint(&source, &arena, &symbols, &functions, &layouts, index - 1, depth + 1);
    }
    if (node.kind == 310 || node.kind == 324) {
        let callee = index - 1;
        let remaining = node.children - 1;
        if (node.kind == 324) { remaining = remaining - 1; }
        while (remaining > 0) { callee = previous(&arena, callee); remaining = remaining - 1; }
        let calleeNode = callee;
        if (node.kind == 324) { calleeNode = previous(&arena, callee); }
        const target = readNode(&arena, ungroup(&arena, calleeNode));
        if (target.kind != 1) { return -1; }
        const name = nextToken(&source, target.start);
        const slot = binding(&source, &symbols, name);
        if (slot >= 0 && readWord(&symbols, slot + 16) == 2) {
            const id = readWord(&symbols, slot + 8);
            if (id >= 1000000) { return intrinsicResult(id - 1000000); }
            const signature = functionAt(&functions, id);
            if (node.kind == 324) {
                const type = readNode(&arena, callee);
                const argument = contextType(&source, &layouts, &symbols, type.start, type.end);
                if (!isTemplate(signature) || !genericArgument(argument)) { return -1; }
                return substitutedType(signature.result, argument);
            }
            if (!isTemplate(signature)) { return signature.result; }
        }
    }
    const op = operator(node.kind);
    if (op >= 6 || node.kind == 532 || node.kind == 533) { return 1; }
    if (op >= 0 || node.kind == 461) {
        const left = hint(&source, &arena, &symbols, &functions, &layouts, previous(&arena, index - 1), depth + 1);
        if (left >= 0) { return left; }
        return hint(&source, &arena, &symbols, &functions, &layouts, index - 1, depth + 1);
    }
    return -1;
}

function expression(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer,
                    functions: &mut ByteBuffer, signatures: &mut ByteBuffer, layouts: &ByteBuffer, code: &mut ByteBuffer,
                    registers: &mut ByteBuffer, index: i32, count: i32, expected: i32, depth: i32): Emission {
    if (index < 0 || depth >= 64) { return invalid(); }
    const node = readNode(&arena, index);
    if (node.kind == 316) {
        return expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 1, count, expected, depth + 1);
    }
    if (node.kind == 1) {
        const slot = binding(&source, &symbols, nextToken(&source, node.start));
        if (slot < 0 || readWord(&symbols, slot + 16) == 2) { return invalid(); }
        const type = readWord(&symbols, slot + 12);
        if (ownerType(type) || borrowType(type) || sequenceLength(type) > 0) { return invalid(); }
        const dest = allocateValue(&mut registers, &layouts, type);
        const copied = copyValue(&mut code, &layouts, node, type, dest, readWord(&symbols, slot + 8));
        return emitted(dest, type, count + copied);
    }
    if (node.kind == 315) {
        const name = nextToken(&source, node.start);
        const type = contextType(&source, &layouts, &symbols, name.start, name.end);
        if (!aggregate(type) || typeWidth(&layouts, type) != node.children) { return invalid(); }
        const dest = allocateValue(&mut registers, &layouts, type);
        const fields = newBuffer();
        reverseChildren(&arena, index, &mut fields);
        const seen = newBuffer();
        let remaining = node.children;
        while (remaining > 0) { pushI32LE(seen, 0); remaining = remaining - 1; }
        remaining = node.children;
        let instructions = count;
        while (remaining > 0) {
            remaining = remaining - 1;
            const fieldNode = readWord(&fields, remaining * 4);
            const field = readNode(&arena, fieldNode);
            const offset = fieldIndex(&source, &layouts, type, nextToken(&source, field.start));
            if (offset < 0 || readWord(&seen, offset * 4) != 0) { return invalid(); }
            setI32LE(seen, offset * 4, 1);
            const fieldTag = fieldType(&layouts, type, offset);
            const value = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
                fieldNode - 1, instructions, fieldTag, depth + 1);
            if (value.value < 0 || value.type != fieldTag) { return invalid(); }
            copy(&mut code, field, dest + offset, value.value);
            instructions = value.instructions + 1;
        }
        return emitted(dest, type, instructions);
    }
    if (node.kind == 311) {
        const base = sequenceBinding(&source, &arena, &symbols, previous(&arena, index - 1));
        const length = sequenceLength(base.type);
        if (base.value < 0 || length == 0) { return invalid(); }
        const offset = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
            &mut code, &mut registers, index - 1, count, 2, depth + 1);
        if (offset.value < 0 || offset.type != 2) { return invalid(); }
        const dest = allocate(&mut registers, 2);
        span(&mut code, node.start, node.end);
        pushByte(code, 9);
        pushI32LE(code, dest);
        pushI32LE(code, base.value);
        pushI32LE(code, length);
        pushI32LE(code, offset.value);
        return emitted(dest, 2, offset.instructions + 1);
    }
    if (node.kind == 312) {
        const name = readNode(&arena, index - 1);
        const local = sequenceBinding(&source, &arena, &symbols, index - 2);
        const length = sequenceLength(local.type);
        if (local.value >= 0 && length > 0 && lengthName(&source, name)) {
            return emitted(load(&mut code, &mut registers, node, 2, length as i64), 2, count + 1);
        }
        const base = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 2, count, -1, depth + 1);
        if (base.value < 0) { return invalid(); }
        const offset = fieldIndex(&source, &layouts, base.type, nextToken(&source, name.start));
        if (offset < 0) { return invalid(); }
        return emitted(base.value + offset, fieldType(&layouts, base.type, offset), base.instructions);
    }
    if (node.kind == 209 || node.kind == 210) {
        let value: i64 = 0;
        if (node.kind == 209) { value = 1; }
        return emitted(load(&mut code, &mut registers, node, 1, value), 1, count + 1);
    }
    if (node.kind == 2 || node.kind == 320) {
        let literalNode = node;
        if (node.kind == 320) {
            let child = index - 1;
            literalNode = readNode(&arena, child);
            while (literalNode.kind == 316) {
                child = child - 1;
                literalNode = readNode(&arena, child);
            }
        }
        if (literalNode.kind == 2) {
            let type = 2;
            if (integer(expected)) { type = expected; }
            const value = literal(&source, literalNode.start, literalNode.end, type, node.kind == 320);
            if (!value.valid) { return invalid(); }
            return emitted(load(&mut code, &mut registers, node, type, value.value), type, count + 1);
        }
    }
    if (node.kind == 320 || node.kind == 321) {
        let type = expected;
        if (node.kind == 321) { type = 1; }
        const operand = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 1, count, type, depth + 1);
        if (operand.value < 0) { return invalid(); }
        let op = 1;
        if (node.kind == 321) {
            if (operand.type != 1) { return invalid(); }
            op = 5;
        } else if (!integer(operand.type)) { return invalid(); }
        const dest = allocate(&mut registers, operand.type);
        span(&mut code, node.start, node.end);
        pushByte(code, 2);
        pushByte(code, op);
        pushI32LE(code, dest);
        pushI32LE(code, operand.value);
        return emitted(dest, operand.type, operand.instructions + 1);
    }
    if (node.kind == 313) {
        const target = readNode(&arena, index - 1);
        const type = contextType(&source, &layouts, &symbols, target.start, target.end);
        if (!integer(type)) { return invalid(); }
        const operand = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 2, count, -1, depth + 1);
        if (operand.value < 0 || !integer(operand.type)) { return invalid(); }
        if (operand.type == type) { return operand; }
        const dest = allocate(&mut registers, type);
        span(&mut code, node.start, node.end);
        pushByte(code, 4);
        pushI32LE(code, dest);
        pushI32LE(code, operand.value);
        return emitted(dest, type, operand.instructions + 1);
    }
    if (node.kind == 310 || node.kind == 324) {
        const children = newBuffer();
        reverseChildren(&arena, index, &mut children);
        const calleeIndex = readWord(&children, (node.children - 1) * 4);
        const callee = readNode(&arena, ungroup(&arena, calleeIndex));
        let remaining = node.children - 1;
        if (callee.kind != 1) { return invalid(); }
        const name = nextToken(&source, callee.start);
        const slot = binding(&source, &symbols, name);
        if (slot < 0 || readWord(&symbols, slot + 16) != 2) { return invalid(); }
        let id = readWord(&symbols, slot + 8);
        if (node.kind == 324) {
            if (id >= 1000000) { return invalid(); }
            remaining = remaining - 1;
            const type = readNode(&arena, readWord(&children, remaining * 4));
            const argument = contextType(&source, &layouts, &symbols, type.start, type.end);
            id = specialize(&mut functions, &mut signatures, id, argument);
            if (id < 0) { return invalid(); }
        }
        if (id >= 1000000) {
            return intrinsicCall(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
                &mut code, &mut registers, &children, node, id - 1000000, count, depth);
        }
        const signature = functionAt(&functions, id);
        if (isTemplate(signature) || signature.parameters != remaining ||
            (signature.unsafeBody && readWord(&symbols, 16) == 0)) { return invalid(); }
        const arguments = newBuffer();
        const borrows = newBuffer();
        let current = count;
        while (remaining > 0) {
            remaining = remaining - 1;
            const type = readWord(&signatures, signature.parameterStart + (signature.parameters - 1 - remaining) * 4);
            const index = readWord(&children, remaining * 4);
            if (borrowType(type)) {
                const supplied = readNode(&arena, index);
                const exclusive = type == 2000004;
                if ((exclusive && supplied.kind != 323) || (!exclusive && supplied.kind != 322)) { return invalid(); }
                const arg = resource(&source, &arena, &symbols, index - 1);
                if (arg.value < 0 || !bufferType(arg.type) || (exclusive && !writableBuffer(arg.type))) { return invalid(); }
                let previous = 0;
                while (previous < byteLength(borrows)) {
                    if (readWord(&borrows, previous) == arg.value && (exclusive || readWord(&borrows, previous + 4) == 1)) {
                        return invalid();
                    }
                    previous = previous + 8;
                }
                pushI32LE(borrows, arg.value);
                if (exclusive) { pushI32LE(borrows, 1); } else { pushI32LE(borrows, 0); }
                pushI32LE(arguments, arg.value);
            } else {
                const arg = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
                    index, current, type, depth + 1);
                if (arg.value < 0 || arg.type != type) { return invalid(); }
                let offset = 0;
                while (offset < typeWidth(&layouts, type)) {
                    pushI32LE(arguments, arg.value + offset);
                    offset = offset + 1;
                }
                current = arg.instructions;
            }
        }
        let dest = -2;
        if (signature.result != 0) { dest = allocateValue(&mut registers, &layouts, signature.result); }
        span(&mut code, node.start, node.end);
        pushByte(code, 5);
        if (dest == -2) { pushI32LE(code, -1); } else { pushI32LE(code, dest); }
        pushI32LE(code, signature.bytecode);
        pushI32LE(code, byteLength(arguments) / 4);
        appendBytes(&arguments, &mut code);
        return emitted(dest, signature.result, current + 1);
    }
    if (node.kind == 532 || node.kind == 533) {
        const leftIndex = previous(&arena, index - 1);
        const left = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            leftIndex, count, 1, depth + 1);
        if (left.value < 0 || left.type != 1) { return invalid(); }
        const dest = allocate(&mut registers, 1);
        copy(&mut code, node, dest, left.value);
        const skip = branch(&mut code, node, left.value, node.kind == 533);
        const right = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 1, left.instructions + 2, 1, depth + 1);
        if (right.value < 0 || right.type != 1) { return invalid(); }
        copy(&mut code, node, dest, right.value);
        setI32LE(code, skip, right.instructions + 1);
        return emitted(dest, 1, right.instructions + 1);
    }
    const op = operator(node.kind);
    if (node.kind != 461 && op < 0) { return invalid(); }
    const leftIndex = previous(&arena, index - 1);
    if (node.kind == 461) {
        let lhs = readNode(&arena, leftIndex);
        let field = -1;
        if (lhs.kind == 312) {
            field = leftIndex - 1;
            lhs = readNode(&arena, leftIndex - 2);
        }
        if (lhs.kind != 1) { return invalid(); }
        const slot = binding(&source, &symbols, nextToken(&source, lhs.start));
        if (slot < 0 || readWord(&symbols, slot + 16) != 1) { return invalid(); }
        let type = readWord(&symbols, slot + 12);
        if (ownerType(type) || borrowType(type)) { return invalid(); }
        let dest = readWord(&symbols, slot + 8);
        if (field >= 0) {
            const name = readNode(&arena, field);
            const offset = fieldIndex(&source, &layouts, type, nextToken(&source, name.start));
            if (offset < 0) { return invalid(); }
            dest = dest + offset;
            type = fieldType(&layouts, type, offset);
        }
        const right = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 1, count, type, depth + 1);
        if (right.value < 0 || right.type != type) { return invalid(); }
        const copied = copyValue(&mut code, &layouts, node, type, dest, right.value);
        return emitted(right.value, type, right.instructions + copied);
    }
    let type = hint(&source, &arena, &symbols, &functions, &layouts, leftIndex, 0);
    if (type < 0) { type = hint(&source, &arena, &symbols, &functions, &layouts, index - 1, 0); }
    if (type < 0 && op < 6 && integer(expected)) { type = expected; }
    const left = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
        leftIndex, count, type, depth + 1);
    if (left.value < 0 || (!integer(left.type) && !(left.type == 1 && (op == 6 || op == 7)))) { return invalid(); }
    const right = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
        index - 1, left.instructions, left.type, depth + 1);
    if (right.value < 0 || right.type != left.type) { return invalid(); }
    let result = left.type;
    if (op >= 6) { result = 1; }
    const dest = allocate(&mut registers, result);
    span(&mut code, node.start, node.end);
    pushByte(code, 3);
    pushByte(code, op);
    pushI32LE(code, dest);
    pushI32LE(code, left.value);
    pushI32LE(code, right.value);
    return emitted(dest, result, right.instructions + 1);
}

function appendBytes(input: &ByteBuffer, output: &mut ByteBuffer): void {
    let offset = 0;
    const length = byteLength(input);
    while (offset < length) {
        pushByte(output, byteAt(input, offset));
        offset = offset + 1;
    }
}

struct Flow {
    instructions: i32;
    fallsThrough: bool;
}

function flow(instructions: i32, fallsThrough: bool): Flow {
    return Flow { instructions: instructions, fallsThrough: fallsThrough };
}

function dropBindings(symbols: &ByteBuffer, code: &mut ByteBuffer, node: SyntaxNode, floor: i32): i32 {
    let offset = byteLength(symbols);
    let count = 0;
    while (offset > floor) {
        offset = offset - 20;
        if (ownerType(readWord(&symbols, offset + 12)) && readWord(&symbols, offset + 16) != 3) {
            span(&mut code, node.start, node.end);
            pushByte(code, 14);
            pushI32LE(code, readWord(&symbols, offset + 8));
            count = count + 1;
        }
    }
    return count;
}

struct LoopContext {
    header: i32;
    floor: i32;
}

function block(source: &ByteBuffer, arena: &ByteBuffer, functions: &mut ByteBuffer, signatures: &mut ByteBuffer, layouts: &ByteBuffer,
               symbols: &mut ByteBuffer, code: &mut ByteBuffer, registers: &mut ByteBuffer,
               index: i32, count: i32, result: i32, floor: i32, depth: i32,
               loop: LoopContext, exits: &mut ByteBuffer): Flow {
    const saved = byteLength(symbols);
    const statements = newBuffer();
    reverseChildren(&arena, index, &mut statements);
    let remaining = byteLength(statements) / 4;
    let state = flow(count, true);
    while (remaining > 0) {
        remaining = remaining - 1;
        const statementIndex = readWord(&statements, remaining * 4);
        if (state.fallsThrough) {
            state = statement(&source, &arena, &mut functions, &mut signatures, &layouts, &mut symbols, &mut code, &mut registers,
                statementIndex, state.instructions, result, floor, depth, loop, &mut exits);
            if (state.instructions < 0) { return state; }
        } else {
            // Validate unreachable statements without putting unreachable instructions in the artifact.
            const discarded = newBuffer();
            const discardedExits = newBuffer();
            const checked = statement(&source, &arena, &mut functions, &mut signatures, &layouts, &mut symbols,
                &mut discarded, &mut registers, statementIndex, 0, result, floor, depth, loop, &mut discardedExits);
            if (checked.instructions < 0) { return checked; }
        }
    }
    if (state.fallsThrough) {
        state = flow(state.instructions + dropBindings(&symbols, &mut code, readNode(&arena, index), saved), true);
    }
    truncateBytes(symbols, saved);
    return state;
}

function statement(source: &ByteBuffer, arena: &ByteBuffer, functions: &mut ByteBuffer, signatures: &mut ByteBuffer, layouts: &ByteBuffer,
                   symbols: &mut ByteBuffer, code: &mut ByteBuffer, registers: &mut ByteBuffer,
                   index: i32, count: i32, result: i32, floor: i32, depth: i32,
               loop: LoopContext, exits: &mut ByteBuffer): Flow {
    if (depth >= 48) { return flow(-1, false); }
    const node = readNode(&arena, index);
    if (node.kind == 302) {
        return block(&source, &arena, &mut functions, &mut signatures, &layouts, &mut symbols, &mut code, &mut registers,
            index, count, result, byteLength(symbols), depth + 1, loop, &mut exits);
    }
    if (node.kind == 203 || node.kind == 204) {
        const keyword = nextToken(&source, node.start);
        const name = nextToken(&source, keyword.end);
        if (binding(&source, &symbols, name) >= floor) { return flow(-1, false); }
        let expected = -1;
        if (node.children == 2) {
            const type = readNode(&arena, previous(&arena, index - 1));
            const opening = nextToken(&source, type.start);
            if (opening.kind == 91) {
                const end = nextToken(&source, opening.end);
                const element = nextToken(&source, end.end);
                const view = sequenceBinding(&source, &arena, &symbols, index - 1);
                if (node.kind != 204 || scalarType(&source, element.start, element.end) != 2
                    || view.value < 0 || sequenceLength(view.type) == 0) { return flow(-1, false); }
                addBinding(&mut symbols, name, view.value, view.type, false);
                return flow(count, true);
            }
            expected = contextType(&source, &layouts, &symbols, type.start, type.end);
            if (expected <= 0 || borrowType(expected) || ownerType(expected)) { return flow(-1, false); }
        }
        let initializer = index - 1;
        while (readNode(&arena, initializer).kind == 316) { initializer = initializer - 1; }
        const leaf = readNode(&arena, initializer);
        if (leaf.kind == 317) {
            if (node.kind != 204 || expected >= 0 || leaf.children < 1 || leaf.children > 1024) {
                return flow(-1, false);
            }
            const elements = newBuffer();
            reverseChildren(&arena, initializer, &mut elements);
            const base = byteLength(registers);
            let remaining = leaf.children;
            while (remaining > 0) {
                allocate(&mut registers, 2);
                remaining = remaining - 1;
            }
            remaining = leaf.children;
            let instructions = count;
            while (remaining > 0) {
                remaining = remaining - 1;
                const element = readWord(&elements, remaining * 4);
                const value = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts,
                    &mut code, &mut registers, element, instructions, 2, 0);
                if (value.value < 0 || value.type != 2) { return flow(-1, false); }
                copy(&mut code, readNode(&arena, element), base + leaf.children - 1 - remaining, value.value);
                instructions = value.instructions + 1;
            }
            addBinding(&mut symbols, name, base, 3000000 + leaf.children, false);
            return flow(instructions, true);
        }
        if (leaf.kind == 1) {
            const sourceSlot = binding(&source, &symbols, nextToken(&source, leaf.start));
            if (sourceSlot >= 0) {
                const type = readWord(&symbols, sourceSlot + 12);
                if (ownerType(type)) {
                    if (sourceSlot < floor || node.kind != 204 || expected >= 0 || readWord(&symbols, sourceSlot + 16) == 3) {
                        return flow(-1, false);
                    }
                    const dest = allocateValue(&mut registers, &layouts, type);
                    span(&mut code, node.start, node.end);
                    pushByte(code, 11);
                    pushI32LE(code, dest);
                    pushI32LE(code, readWord(&symbols, sourceSlot + 8));
                    setI32LE(symbols, sourceSlot + 16, 3);
                    addBinding(&mut symbols, name, dest, type, false);
                    return flow(count + 1, true);
                }
            }
        }
        const value = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            index - 1, count, expected, 0);
        if (value.value < 0 || (expected >= 0 && value.type != expected)) { return flow(-1, false); }
        if (ownerType(value.type)) {
            if (node.kind != 204 || expected >= 0) { return flow(-1, false); }
            addBinding(&mut symbols, name, value.value, value.type, false);
            return flow(value.instructions, true);
        }
        const local = allocateValue(&mut registers, &layouts, value.type);
        const copied = copyValue(&mut code, &layouts, node, value.type, local, value.value);
        addBinding(&mut symbols, name, local, value.type, node.kind == 203);
        return flow(value.instructions + copied, true);
    }
    if (node.kind == 303 || node.kind == 202) {
        let value = emitted(-2, 0, count);
        if (node.children == 1) {
            let expected = -1;
            if (node.kind == 202) { expected = result; }
            value = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
                index - 1, count, expected, 0);
            if (value.value == -1) { return flow(-1, false); }
        }
        if (node.kind == 303) {
            if (ownerType(value.type)) { return flow(-1, false); }
            return flow(value.instructions, true);
        }
        if (value.type != result || (result == 0 && node.children != 0)) { return flow(-1, false); }
        const drops = dropBindings(&symbols, &mut code, node, 4);
        span(&mut code, node.start, node.end);
        pushByte(code, 8);
        if (value.value == -2) { pushI32LE(code, -1); } else { pushI32LE(code, value.value); }
        return flow(value.instructions + drops + 1, false);
    }
    if (node.kind == 217 || node.kind == 218) {
        if (loop.floor < 0) { return flow(-1, false); }
        const drops = dropBindings(&symbols, &mut code, node, loop.floor);
        if (node.kind == 217) {
            pushI32LE(exits, jump(&mut code, node, 0));
        } else {
            jump(&mut code, node, loop.header);
        }
        return flow(count + drops + 1, false);
    }
    if (node.kind == 205 || node.kind == 207) {
        let yes = index - 1;
        if (node.children == 3) { yes = previous(&arena, yes); }
        const condition = expression(&source, &arena, &symbols, &mut functions, &mut signatures, &layouts, &mut code, &mut registers,
            previous(&arena, yes), count, 1, 0);
        if (condition.value < 0 || condition.type != 1) { return flow(-1, false); }
        const otherwise = branch(&mut code, node, condition.value, false);
        let bodyLoop = loop;
        const savedExits = byteLength(exits);
        if (node.kind == 207) {
            bodyLoop = LoopContext { header: count, floor: byteLength(symbols) };
        }
        const passed = statement(&source, &arena, &mut functions, &mut signatures, &layouts, &mut symbols, &mut code, &mut registers,
            yes, condition.instructions + 1, result, floor, depth + 1, bodyLoop, &mut exits);
        if (passed.instructions < 0) { return passed; }
        let next = passed.instructions;
        if (node.kind == 207 && passed.fallsThrough) {
            jump(&mut code, node, count);
            next = next + 1;
        }
        if (node.kind == 207) {
            let patch = savedExits;
            while (patch < byteLength(exits)) {
                setI32LE(code, readWord(&exits, patch), next);
                patch = patch + 4;
            }
            truncateBytes(exits, savedExits);
        }
        if (node.children != 3) {
            setI32LE(code, otherwise, next);
            return flow(next, true);
        }
        let finish = -1;
        if (passed.fallsThrough) {
            finish = jump(&mut code, node, 0);
            next = next + 1;
        }
        setI32LE(code, otherwise, next);
        const alternate = statement(&source, &arena, &mut functions, &mut signatures, &layouts, &mut symbols, &mut code, &mut registers,
            index - 1, next, result, floor, depth + 1, loop, &mut exits);
        if (alternate.instructions < 0) { return alternate; }
        if (finish >= 0) { setI32LE(code, finish, alternate.instructions); }
        return flow(alternate.instructions, passed.fallsThrough || alternate.fallsThrough);
    }
    return flow(-1, false);
}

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
                        signatures: &mut ByteBuffer, layouts: &ByteBuffer, imports: &ByteBuffer, definition: FunctionSymbol, artifact: &mut ByteBuffer, native: bool): bool {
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
        if (binding(&source, &symbols, name) >= floor) { return false; }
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
        if (lowered.instructions < 0) { return false; }
        instructions = lowered.instructions;
        if (lowered.fallsThrough) {
            if (definition.result != 0) { return false; }
            const body = readNode(&arena, definition.node - 1);
            span(&mut code, body.start, body.end);
            pushByte(code, 8);
            pushI32LE(code, -1);
            instructions = instructions + 1;
        }
    }
    const nameLength = byteLength(artifact);
    pushI32LE(artifact, definition.length);
    let name = 0;
    while (name < definition.length) {
        pushByte(artifact, byteAt(source, definition.name + name));
        name = name + 1;
    }
    if (definition.replacement > 0) {
        pushByte(artifact, 95);
        pushByte(artifact, 95);
        if (!appendI32(definition.replacement, &mut artifact)) { return false; }
        setI32LE(artifact, nameLength, byteLength(artifact) - nameLength - 4);
    }
    if (native) { pushByte(artifact, definition.abi); }
    pushI32LE(artifact, paramRegisters);
    const results = typeWidth(&layouts, definition.result);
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
    return true;
}

export struct EncodingResult {
    valid: bool;
    module: i32;
    offset: i32;
    requiresNative: bool;
}

export function encodeLocals(source: &ByteBuffer, arena: &ByteBuffer, modules: &ByteBuffer,
                             edges: &ByteBuffer, artifact: &mut ByteBuffer, native: bool): EncodingResult {
    const functions = newBuffer();
    const signatures = newBuffer();
    const imports = newBuffer();
    const layouts = newBuffer();
    const invalidProject = EncodingResult { valid: false, module: -1, offset: 0, requiresNative: false };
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
            return EncodingResult { valid: false, module: definition.module, offset: definition.name, requiresNative: true };
        }
        if (!isTemplate(definition) && !encodeFunction(&source, &arena, &mut functions, &mut signatures, &layouts, &imports, definition, &mut artifact, native)) {
            return EncodingResult { valid: false, module: definition.module, offset: definition.name, requiresNative: false };
        }
        index = index + 1;
    }
    setI32LE(artifact, 12, codeCount(&functions));
    return EncodingResult { valid: true, module: -1, offset: 0, requiresNative: false };
}
