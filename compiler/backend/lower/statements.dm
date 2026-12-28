import { byteLength, newBuffer, pushByte, pushI32LE, setI32LE, truncateBytes } from "std/bytes";
import { SyntaxNode, readNode, readWord, previous } from "../../frontend/arena.dm";
import { nextToken } from "../../frontend/tokens.dm";
import { scalarType, ownerType, borrowType } from "../../semantic/types.dm";
import { span } from "../constant_bytecode.dm";
import { reverseChildren } from "../../semantic/symbols.dm";
import { emitted, allocate, binding, addBinding, copy, allocateValue, copyValue, branch, jump, sequenceLength, sequenceBinding } from "./registers.dm";
import { contextType, expression } from "./expressions.dm";

export struct Flow {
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

export struct LoopContext {
    header: i32;
    floor: i32;
}

export function block(source: &ByteBuffer, arena: &ByteBuffer, functions: &mut ByteBuffer, signatures: &mut ByteBuffer, layouts: &ByteBuffer,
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
