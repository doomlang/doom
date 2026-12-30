import { Token, nextToken } from "./tokens.dm";
import { firstInvalidOffset } from "std/utf8";
import { appendNode, readNode, ungroup } from "./arena.dm";
import { byteAt, byteLength } from "std/bytes";

struct Sequence {
    end: i32;
    count: i32;
}

// A nonnegative cursor is the next unread byte. Errors encode the first
// offending byte as -(offset + 1), including errors at EOF.
function fail(token: Token): i32 {
    return -token.start - 1;
}

function skipMut(source: &ByteBuffer, position: i32): i32 {
    const next = nextToken(&source, position);
    if (next.kind == 1 && next.end - next.start == 3 && byteAt(source, next.start) == 109
        && byteAt(source, next.start + 1) == 117 && byteAt(source, next.start + 2) == 116) {
        return next.end;
    }
    return position;
}

function expect(source: &ByteBuffer, position: i32, kind: i32): i32 {
    if (position < 0) { return position; }
    const token = nextToken(&source, position);
    if (token.kind != kind) { return fail(token); }
    return token.end;
}

function power(kind: i32): i32 {
    if (kind == 61) { return 1; }
    if (kind == 133) { return 2; }
    if (kind == 132) { return 3; }
    if (kind == 128 || kind == 129) { return 4; }
    if (kind == 60 || kind == 62 || kind == 130 || kind == 131) { return 5; }
    if (kind == 43 || kind == 45) { return 6; }
    if (kind == 42 || kind == 47 || kind == 37) { return 7; }
    if (kind == 208) { return 8; }
    if (kind == 40 || kind == 46 || kind == 91) { return 11; }
    return 0;
}

function callPower(source: &ByteBuffer, output: &ByteBuffer, operator: Token): i32 {
    if (readNode(&output, ungroup(&output, byteLength(output) / 16 - 1)).kind == 1) {
        const type = nextToken(&source, operator.end);
        if (type.kind == 1) {
            const close = nextToken(&source, type.end);
            if (close.kind == 62 && nextToken(&source, close.end).kind == 40) { return 11; }
        }
    }
    return 5; // Ordinary less-than comparison.
}

function values(source: &ByteBuffer, output: &mut ByteBuffer, start: i32, close: i32,
                depth: i32, trailing: bool): Sequence {
    let position = start;
    let count = 0;
    let token = nextToken(&source, position);
    if (token.kind == close) { return Sequence { end: token.end, count: count }; }
    while (true) {
        position = expression(&source, &mut output, position, 1, depth);
        if (position < 0) { return Sequence { end: position, count: count }; }
        count = count + 1;
        token = nextToken(&source, position);
        if (token.kind == close) { return Sequence { end: token.end, count: count }; }
        if (token.kind != 44) { return Sequence { end: fail(token), count: count }; }
        position = token.end;
        token = nextToken(&source, position);
        if (trailing && token.kind == close) { return Sequence { end: token.end, count: count }; }
    }
    return Sequence { end: position, count: count };
}

function construct(source: &ByteBuffer, output: &mut ByteBuffer, name: Token, start: i32, depth: i32): i32 {
    let field = nextToken(&source, start);
    let count = 0;
    while (field.kind != 125) {
        if (field.kind != 1) { return fail(field); }
        let position = expect(&source, field.end, 58);
        if (position < 0) { return position; }
        position = expression(&source, &mut output, position, 1, depth);
        if (position < 0) { return position; }
        position = appendNode(&mut output, 314, field.start, position, 1);
        if (position < 0) { return position; }
        count = count + 1;
        field = nextToken(&source, position);
        if (field.kind != 125) {
            if (field.kind != 44) { return fail(field); }
            field = nextToken(&source, field.end);
        }
    }
    return appendNode(&mut output, 315, name.start, field.end, count);
}

function expression(source: &ByteBuffer, output: &mut ByteBuffer, start: i32, minimum: i32, depth: i32): i32 {
    const first = nextToken(&source, start);
    if (depth >= 48) { return fail(first); }
    let position = first.end;
    if (first.kind == 40) {
        position = expect(&source, expression(&source, &mut output, position, 1, depth + 1), 41);
        position = appendNode(&mut output, 316, first.start, position, 1);
    } else if (first.kind == 91) {
        const elements = values(&source, &mut output, position, 93, depth + 1, true);
        position = elements.end;
        position = appendNode(&mut output, 317, first.start, position, elements.count);
    } else if (first.kind == 45 || first.kind == 33 || first.kind == 38) {
        let kind = 320;
        if (first.kind == 33) { kind = 321; }
        if (first.kind == 38) {
            const before = position;
            position = skipMut(&source, position);
            kind = 322;
            if (position != before) { kind = 323; }
        }
        position = expression(&source, &mut output, position, 10, depth + 1);
        position = appendNode(&mut output, kind, first.start, position, 1);
    } else if (first.kind == 1) {
        const following = nextToken(&source, position);
        if (following.kind == 123) {
            position = construct(&source, &mut output, first, following.end, depth + 1);
        } else {
            position = appendNode(&mut output, first.kind, first.start, first.end, 0);
        }
    } else if (first.kind == 2 || first.kind == 3 || first.kind == 209 || first.kind == 210) {
        position = appendNode(&mut output, first.kind, first.start, first.end, 0);
    } else {
        return fail(first);
    }
    if (position < 0) { return position; }

    let operator = nextToken(&source, position);
    let binding = power(operator.kind);
    if (operator.kind == 60) { binding = callPower(&source, &output, operator); }
    let chain = 0;
    while (binding >= minimum) {
        chain = chain + 1;
        if (chain >= 128) { return fail(operator); }
        let kind = 400 + operator.kind;
        let count = 2;
        if (operator.kind == 60 && binding == 11) {
            const type = nextToken(&source, operator.end);
            const typeEnd = appendNode(&mut output, 301, type.start, type.end, 0);
            if (typeEnd < 0) { return typeEnd; }
            const open = nextToken(&source, nextToken(&source, type.end).end);
            const arguments = values(&source, &mut output, open.end, 41, depth + 1, false);
            position = arguments.end;
            count = arguments.count + 2;
            kind = 324;
        } else if (operator.kind == 40) {
            const arguments = values(&source, &mut output, operator.end, 41, depth + 1, false);
            position = arguments.end;
            count = arguments.count + 1;
            kind = 310;
        } else if (operator.kind == 91) {
            position = expect(&source, expression(&source, &mut output, operator.end, 1, depth + 1), 93);
            kind = 311;
        } else if (operator.kind == 46 || operator.kind == 208) {
            const name = nextToken(&source, operator.end);
            if (name.kind != 1) { return fail(name); }
            kind = 312;
            let nameKind = 1;
            if (operator.kind == 208) { kind = 313; nameKind = 301; }
            position = appendNode(&mut output, nameKind, name.start, name.end, 0);
        } else {
            let right = binding + 1;
            if (operator.kind == 61) { right = binding; }
            position = expression(&source, &mut output, operator.end, right, depth + 1);
        }
        if (position < 0) { return position; }
        position = appendNode(&mut output, kind, first.start, position, count);
        if (position < 0) { return position; }
        operator = nextToken(&source, position);
        binding = power(operator.kind);
        if (operator.kind == 60) { binding = callPower(&source, &output, operator); }
    }
    return position;
}

function variable(source: &ByteBuffer, output: &mut ByteBuffer, first: Token): i32 {
    let position = expect(&source, first.end, 1);
    if (position < 0) { return position; }
    let count = 1;
    const next = nextToken(&source, position);
    if (next.kind == 58) {
        position = next.end;
        const type = nextToken(&source, position);
        if (type.kind == 91) { position = expect(&source, type.end, 93); }
        position = expect(&source, position, 1);
        position = appendNode(&mut output, 301, type.start, position, 0);
        if (position < 0) { return position; }
        count = count + 1;
    }
    position = expect(&source, position, 61);
    if (position < 0) { return position; }
    position = expect(&source, expression(&source, &mut output, position, 1, 0), 59);
    return appendNode(&mut output, first.kind, first.start, position, count);
}

function block(source: &ByteBuffer, output: &mut ByteBuffer, start: i32, depth: i32): i32 {
    const opening = nextToken(&source, start);
    if (opening.kind != 123 || depth >= 48) { return fail(opening); }
    let position = opening.end;
    let count = 0;
    let next = nextToken(&source, position);
    while (next.kind != 125) {
        position = statement(&source, &mut output, next, depth);
        if (position < 0) { return position; }
        count = count + 1;
        next = nextToken(&source, position);
    }
    return appendNode(&mut output, 302, opening.start, next.end, count);
}

function statement(source: &ByteBuffer, output: &mut ByteBuffer, first: Token, depth: i32): i32 {
    const start = first.start;
    if (depth >= 48) { return fail(first); }
    if (first.kind == 123) { return block(&source, &mut output, start, depth + 1); }
    if (first.kind == 203 || first.kind == 204) { return variable(&source, &mut output, first); }
    if (first.kind == 217 || first.kind == 218) {
        const end = expect(&source, first.end, 59);
        return appendNode(&mut output, first.kind, first.start, end, 0);
    }
    if (first.kind == 202) {
        const next = nextToken(&source, first.end);
        if (next.kind == 59) {
            return appendNode(&mut output, 202, first.start, next.end, 0);
        }
        const end = expect(&source, expression(&source, &mut output, first.end, 1, 0), 59);
        return appendNode(&mut output, 202, first.start, end, 1);
    }
    if (first.kind == 205 || first.kind == 207) {
        let position = expect(&source, first.end, 40);
        if (position < 0) { return position; }
        position = expect(&source, expression(&source, &mut output, position, 1, 0), 41);
        if (position < 0) { return position; }
        position = block(&source, &mut output, position, depth + 1);
        if (position < 0) { return position; }
        let count = 2;
        const next = nextToken(&source, position);
        if (first.kind == 205 && next.kind == 206) {
            const alternative = nextToken(&source, next.end);
            if (alternative.kind == 205) {
                position = statement(&source, &mut output, alternative, depth + 1);
            } else {
                position = block(&source, &mut output, next.end, depth + 1);
            }
            if (position < 0) { return position; }
            count = 3;
        }
        return appendNode(&mut output, first.kind, first.start, position, count);
    }
    const end = expect(&source, expression(&source, &mut output, start, 1, 0), 59);
    return appendNode(&mut output, 303, first.start, end, 1);
}

function functionDeclaration(source: &ByteBuffer, output: &mut ByteBuffer, start: i32,
                             origin: i32, foreign: bool): i32 {
    let position = expect(&source, expect(&source, start, 201), 1);
    if (position < 0) { return position; }
    const afterName = nextToken(&source, position);
    let count = 0;
    if (afterName.kind == 60) {
        const parameter = nextToken(&source, afterName.end);
        if (parameter.kind != 1) { return fail(parameter); }
        position = expect(&source, parameter.end, 62);
        if (position < 0) { return position; }
        const genericEnd = appendNode(&mut output, 325, parameter.start, parameter.end, 0);
        if (genericEnd < 0) { return genericEnd; }
        count = 1;
    }
    position = expect(&source, position, 40);
    if (position < 0) { return position; }
    let next = nextToken(&source, position);
    if (next.kind != 41) {
        let more = true;
        while (more) {
            const parameter = nextToken(&source, position);
            position = expect(&source, expect(&source, position, 1), 58);
            if (position < 0) { return position; }
            const type = nextToken(&source, position);
            if (type.kind == 38) { position = skipMut(&source, type.end); }
            position = expect(&source, position, 1);
            position = appendNode(&mut output, 301, type.start, position, 0);
            position = appendNode(&mut output, 304, parameter.start, position, 1);
            if (position < 0) { return position; }
            count = count + 1;
            next = nextToken(&source, position);
            more = next.kind == 44;
            if (more) { position = next.end; }
        }
    }
    position = expect(&source, expect(&source, position, 41), 58);
    if (position < 0) { return position; }
    const result = nextToken(&source, position);
    if (result.kind != 1) { return fail(result); }
    const typeEnd = appendNode(&mut output, 301, result.start, result.end, 0);
    if (typeEnd < 0) { return typeEnd; }
    if (foreign) {
        position = expect(&source, result.end, 59);
    } else {
        position = block(&source, &mut output, result.end, 0);
        count = count + 1;
    }
    return appendNode(&mut output, 201, origin, position, count + 1);
}

function importDeclaration(source: &ByteBuffer, output: &mut ByteBuffer, first: Token): i32 {
    let position = expect(&source, first.end, 123);
    if (position < 0) { return position; }
    let count = 0;
    let more = true;
    while (more) {
        const name = nextToken(&source, position);
        if (name.kind != 1) { return fail(name); }
        const nameEnd = appendNode(&mut output, 1, name.start, name.end, 0);
        if (nameEnd < 0) { return nameEnd; }
        count = count + 1;
        const separator = nextToken(&source, name.end);
        more = separator.kind == 44;
        position = name.end;
        if (more) { position = separator.end; }
    }
    position = expect(&source, expect(&source, position, 125), 215);
    if (position < 0) { return position; }
    const path = nextToken(&source, position);
    if (path.kind != 3) { return fail(path); }
    position = expect(&source, path.end, 59);
    if (position < 0) { return position; }
    const pathEnd = appendNode(&mut output, 3, path.start, path.end, 0);
    if (pathEnd < 0) { return pathEnd; }
    return appendNode(&mut output, 211, first.start, position, count + 1);
}

function structDeclaration(source: &ByteBuffer, output: &mut ByteBuffer, start: i32, origin: i32): i32 {
    let position = expect(&source, expect(&source, start, 1), 123);
    if (position < 0) { return position; }
    let field = nextToken(&source, position);
    let count = 0;
    while (field.kind != 125) {
        position = expect(&source, expect(&source, position, 1), 58);
        if (position < 0) { return position; }
        const type = nextToken(&source, position);
        if (type.kind != 1) { return fail(type); }
        position = expect(&source, type.end, 59);
        if (position < 0) { return position; }
        const typeEnd = appendNode(&mut output, 301, type.start, type.end, 0);
        if (typeEnd < 0) { return typeEnd; }
        position = appendNode(&mut output, 304, field.start, position, 1);
        if (position < 0) { return position; }
        count = count + 1;
        field = nextToken(&source, position);
    }
    return appendNode(&mut output, 216, origin, field.end, count);
}

function declaration(source: &ByteBuffer, output: &mut ByteBuffer, initial: Token): i32 {
    let first = initial;
    let position = first.start;
    const origin = first.start;
    if (first.kind == 211) { return importDeclaration(&source, &mut output, first); }
    const exported = first.kind == 212;
    if (exported) {
        position = first.end;
        first = nextToken(&source, position);
    }
    if (first.kind == 216) { return structDeclaration(&source, &mut output, first.end, origin); }
    if (first.kind == 213) {
        const language = nextToken(&source, first.end);
        if (language.kind != 3 || language.end - language.start != 3
            || byteAt(source, language.start + 1) != 67) { return fail(language); }
        position = language.end;
        if (!exported) {
            position = expect(&source, position, 123);
            if (position < 0) { return position; }
            let member = nextToken(&source, position);
            let count = 0;
            while (member.kind != 125) {
                position = functionDeclaration(&source, &mut output, member.start, member.start, true);
                if (position < 0) { return position; }
                count = count + 1;
                member = nextToken(&source, position);
            }
            return appendNode(&mut output, 213, origin, member.end, count);
        }
        first = nextToken(&source, position);
    }
    position = first.start;
    if (first.kind == 214) { position = first.end; }
    return functionDeclaration(&source, &mut output, position, origin, false);
}

export function parseModule(source: &ByteBuffer, output: &mut ByteBuffer): i32 {
    const invalid = firstInvalidOffset(&source);
    if (invalid >= 0) { return -invalid - 1; }
    return parseValidatedModule(&source, &mut output);
}

// Callers that need to distinguish encoding and grammar errors validate first.
export function parseValidatedModule(source: &ByteBuffer, output: &mut ByteBuffer): i32 {
    let position = 0;
    let count = 0;
    let first = nextToken(&source, position);
    while (first.kind != 0) {
        position = declaration(&source, &mut output, first);
        if (position < 0) { return position; }
        count = count + 1;
        first = nextToken(&source, position);
    }
    return appendNode(&mut output, 300, 0, first.end, count);
}
