import { byteAt, byteLength } from "std/bytes";
import { Token, nextToken } from "../frontend/tokens.dm";
import { SyntaxNode, readNode } from "../frontend/arena.dm";

export struct ConstantProgram {
    valid: bool;
    value: i32;
    expressionStart: i32;
    expressionEnd: i32;
    returnStart: i32;
    returnEnd: i32;
}

export struct Fold {
    valid: bool;
    value: i64;
    previous: i32;
}

function invalidProgram(): ConstantProgram {
    return ConstantProgram {
        valid: false, value: 0, expressionStart: 0, expressionEnd: 0,
        returnStart: 0, returnEnd: 0,
    };
}

function badFold(): Fold {
    return Fold { valid: false, value: 0, previous: -1 };
}

function folded(value: i64, previous: i32): Fold {
    if (value < -2147483648 || value > 2147483647) { return badFold(); }
    return Fold { valid: true, value: value, previous: previous };
}

export function i32Type(source: &ByteBuffer, start: i32, end: i32): bool {
    return end - start == 3 && byteAt(source, start) == 105
        && byteAt(source, start + 1) == 51 && byteAt(source, start + 2) == 50;
}

function mainName(source: &ByteBuffer, token: Token): bool {
    return token.kind == 1 && token.end - token.start == 4
        && byteAt(source, token.start) == 109 && byteAt(source, token.start + 1) == 97
        && byteAt(source, token.start + 2) == 105 && byteAt(source, token.start + 3) == 110;
}

function decimal(source: &ByteBuffer, node: SyntaxNode, previous: i32, limit: i64): Fold {
    let value: i64 = 0;
    let position = node.start;
    while (position < node.end) {
        value = value * 10 + ((byteAt(source, position) - 48) as i64);
        if (value > limit) { return badFold(); }
        position = position + 1;
    }
    return Fold { valid: true, value: value, previous: previous };
}

export function fold(source: &ByteBuffer, arena: &ByteBuffer, index: i32, depth: i32, largeLiteral: bool): Fold {
    if (index < 0 || depth >= 64) { return badFold(); }
    const node = readNode(&arena, index);
    if (node.kind == 2) {
        let limit: i64 = 2147483647;
        if (largeLiteral) { limit = 2147483648; }
        return decimal(&source, node, index - 1, limit);
    }
    if (node.kind == 316) { return fold(&source, &arena, index - 1, depth + 1, largeLiteral); }
    if (node.kind == 320) {
        const operand = fold(&source, &arena, index - 1, depth + 1, true);
        if (!operand.valid) { return badFold(); }
        return folded(-operand.value, operand.previous);
    }
    if (node.kind == 313) {
        if (index < 2) { return badFold(); }
        const target = readNode(&arena, index - 1);
        if (!i32Type(&source, target.start, target.end)) { return badFold(); }
        return fold(&source, &arena, index - 2, depth + 1, false);
    }
    if (node.kind != 443 && node.kind != 445 && node.kind != 442 && node.kind != 447 && node.kind != 437) {
        return badFold();
    }
    const right = fold(&source, &arena, index - 1, depth + 1, false);
    if (!right.valid) { return badFold(); }
    const left = fold(&source, &arena, right.previous, depth + 1, false);
    if (!left.valid) { return badFold(); }

    if (node.kind == 443) { return folded(left.value + right.value, left.previous); }
    if (node.kind == 445) { return folded(left.value - right.value, left.previous); }
    if (node.kind == 442) { return folded(left.value * right.value, left.previous); }
    if (right.value == 0 || (left.value == -2147483648 && right.value == -1)) { return badFold(); }
    if (node.kind == 447) { return folded(left.value / right.value, left.previous); }
    return folded(left.value % right.value, left.previous);
}

export function entryBlock(source: &ByteBuffer, arena: &ByteBuffer): i32 {
    const nodes = byteLength(arena) / 16;
    if (nodes < 4) { return -1; }
    const root = readNode(&arena, nodes - 1);
    const entry = readNode(&arena, nodes - 2);
    const body = readNode(&arena, nodes - 3);
    if (root.kind != 300 || root.children != 1 || entry.kind != 201 || entry.children != 2 || body.kind != 302) {
        return -1;
    }
    const keyword = nextToken(&source, entry.start);
    if (keyword.kind != 201 || !mainName(&source, nextToken(&source, keyword.end))) { return -1; }
    const result = readNode(&arena, 0);
    if (result.kind != 301 || !i32Type(&source, result.start, result.end)) { return -1; }
    return nodes - 3;
}

export function analyzeConstant(source: &ByteBuffer, arena: &ByteBuffer): ConstantProgram {
    const bodyIndex = entryBlock(&source, &arena);
    if (bodyIndex < 3) { return invalidProgram(); }
    const body = readNode(&arena, bodyIndex);
    const returned = readNode(&arena, bodyIndex - 1);
    if (body.children != 1 || returned.kind != 202 || returned.children != 1) {
        return invalidProgram();
    }
    const expression = readNode(&arena, bodyIndex - 2);
    const value = fold(&source, &arena, bodyIndex - 2, 0, false);
    if (!value.valid || value.previous != 0) { return invalidProgram(); }
    return ConstantProgram {
        valid: true, value: value.value as i32, expressionStart: expression.start,
        expressionEnd: expression.end, returnStart: returned.start, returnEnd: returned.end,
    };
}
