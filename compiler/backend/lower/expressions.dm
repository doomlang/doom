import { byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE } from "std/bytes";
import { SyntaxNode, readNode, readWord, previous, ungroup } from "../../frontend/arena.dm";
import { nextToken } from "../../frontend/tokens.dm";
import { integer, literal, typeWidth, fieldType, fieldIndex, aggregate, ownerType, bufferType, writableBuffer, borrowType } from "../../semantic/types.dm";
import { span } from "../constant_bytecode.dm";
import { functionAt, reverseChildren, isTemplate, specialize, typeInFunction, substitutedType, genericArgument } from "../../semantic/symbols.dm";
import { Emission, invalid, emitted, allocate, binding, copy, load, allocateValue, copyValue, branch, operator, resource, sequenceLength, sequenceBinding, lengthName, appendBytes } from "./registers.dm";

function intrinsicResult(op: i32): i32 {
    if (op == 45) { return 1; }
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
    if (op == 45) {
        if (node.children != 3) { return invalid(); }
        const output = resource(&source, &arena, &symbols, readWord(&children, 4));
        const text = readNode(&arena, readWord(&children, 0));
        if (output.value < 0 || !writableBuffer(output.type) || text.kind != 3 || text.end - text.start - 2 > 4096) {
            return invalid();
        }
        const dest = allocate(&mut registers, 1);
        span(&mut code, node.start, node.end);
        pushByte(code, 45);
        pushI32LE(code, dest);
        pushI32LE(code, output.value);
        pushI32LE(code, text.end - text.start - 2);
        let i = text.start + 1;
        while (i < text.end - 1) {
            pushByte(code, byteAt(source, i));
            i = i + 1;
        }
        return emitted(dest, 1, count + 1);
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

export function contextType(source: &ByteBuffer, layouts: &ByteBuffer, symbols: &ByteBuffer,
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

export function expression(source: &ByteBuffer, arena: &ByteBuffer, symbols: &ByteBuffer,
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
