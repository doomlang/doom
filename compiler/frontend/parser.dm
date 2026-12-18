import { Token, nextToken, invalidUtf8 } from "./tokens.dm";
import { byteAt } from "std/bytes";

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

function values(source: &ByteBuffer, start: i32, close: i32, depth: i32, trailing: bool): i32 {
    let position = start;
    let token = nextToken(&source, position);
    if (token.kind == close) { return token.end; }
    while (true) {
        position = expression(&source, position, 1, depth);
        if (position < 0) { return position; }
        token = nextToken(&source, position);
        if (token.kind == close) { return token.end; }
        if (token.kind != 44) { return fail(token); }
        position = token.end;
        token = nextToken(&source, position);
        if (trailing && token.kind == close) { return token.end; }
    }
    return position;
}

function construct(source: &ByteBuffer, start: i32, depth: i32): i32 {
    let position = start;
    let field = nextToken(&source, position);
    while (field.kind != 125) {
        if (field.kind != 1) { return fail(field); }
        position = expect(&source, field.end, 58);
        if (position < 0) { return position; }
        position = expression(&source, position, 1, depth);
        if (position < 0) { return position; }
        field = nextToken(&source, position);
        if (field.kind == 125) { return field.end; }
        if (field.kind != 44) { return fail(field); }
        field = nextToken(&source, field.end);
    }
    return field.end;
}

function expression(source: &ByteBuffer, start: i32, minimum: i32, depth: i32): i32 {
    const first = nextToken(&source, start);
    if (depth >= 48) { return fail(first); }
    let position = first.end;
    if (first.kind == 40) {
        position = expect(&source, expression(&source, position, 1, depth + 1), 41);
    } else if (first.kind == 91) {
        position = values(&source, position, 93, depth + 1, true);
    } else if (first.kind == 45 || first.kind == 33 || first.kind == 38) {
        if (first.kind == 38) { position = skipMut(&source, position); }
        position = expression(&source, position, 10, depth + 1);
    } else if (first.kind == 1) {
        const following = nextToken(&source, position);
        if (following.kind == 123) {
            position = construct(&source, following.end, depth + 1);
        }
    } else if (first.kind != 2 && first.kind != 3 && first.kind != 209 && first.kind != 210) {
        return fail(first);
    }
    if (position < 0) { return position; }

    let operator = nextToken(&source, position);
    let binding = power(operator.kind);
    let chain = 0;
    while (binding >= minimum) {
        chain = chain + 1;
        if (chain >= 128) { return fail(operator); }
        if (operator.kind == 40) {
            position = values(&source, operator.end, 41, depth + 1, false);
        } else if (operator.kind == 91) {
            position = expect(&source, expression(&source, operator.end, 1, depth + 1), 93);
        } else if (operator.kind == 46 || operator.kind == 208) {
            position = expect(&source, operator.end, 1);
        } else {
            let right = binding + 1;
            if (operator.kind == 61) { right = binding; }
            position = expression(&source, operator.end, right, depth + 1);
        }
        if (position < 0) { return position; }
        operator = nextToken(&source, position);
        binding = power(operator.kind);
    }
    return position;
}

function binding(source: &ByteBuffer, start: i32): i32 {
    let position = expect(&source, start, 1);
    if (position < 0) { return position; }
    const next = nextToken(&source, position);
    if (next.kind == 58) {
        position = next.end;
        const type = nextToken(&source, position);
        if (type.kind == 91) {
            position = expect(&source, type.end, 93);
        }
        position = expect(&source, position, 1);
    }
    position = expect(&source, position, 61);
    if (position < 0) { return position; }
    return expect(&source, expression(&source, position, 1, 0), 59);
}

function block(source: &ByteBuffer, start: i32, depth: i32): i32 {
    let position = expect(&source, start, 123);
    if (position < 0) { return position; }
    let next = nextToken(&source, position);
    if (depth >= 48) { return fail(next); }
    while (next.kind != 125) {
        position = statement(&source, position, depth);
        if (position < 0) { return position; }
        next = nextToken(&source, position);
    }
    return next.end;
}

function statement(source: &ByteBuffer, start: i32, depth: i32): i32 {
    const first = nextToken(&source, start);
    if (depth >= 48) { return fail(first); }
    if (first.kind == 123) { return block(&source, start, depth + 1); }
    if (first.kind == 203 || first.kind == 204) { return binding(&source, first.end); }
    if (first.kind == 202) {
        const next = nextToken(&source, first.end);
        if (next.kind == 59) { return next.end; }
        return expect(&source, expression(&source, first.end, 1, 0), 59);
    }
    if (first.kind == 205 || first.kind == 207) {
        let position = expect(&source, first.end, 40);
        if (position < 0) { return position; }
        position = expect(&source, expression(&source, position, 1, 0), 41);
        if (position < 0) { return position; }
        position = block(&source, position, depth + 1);
        if (position < 0) { return position; }
        const next = nextToken(&source, position);
        if (first.kind == 205 && next.kind == 206) {
            const alternative = nextToken(&source, next.end);
            if (alternative.kind == 205) { return statement(&source, next.end, depth + 1); }
            return block(&source, next.end, depth + 1);
        }
        return position;
    }
    return expect(&source, expression(&source, start, 1, 0), 59);
}

function functionDeclaration(source: &ByteBuffer, start: i32, foreign: bool): i32 {
    let position = expect(&source, expect(&source, expect(&source, start, 201), 1), 40);
    if (position < 0) { return position; }
    let next = nextToken(&source, position);
    if (next.kind != 41) {
        let more = true;
        while (more) {
            position = expect(&source, expect(&source, position, 1), 58);
            if (position < 0) { return position; }
            const type = nextToken(&source, position);
            if (type.kind == 38) { position = skipMut(&source, type.end); }
            position = expect(&source, position, 1);
            if (position < 0) { return position; }
            next = nextToken(&source, position);
            more = next.kind == 44;
            if (more) { position = next.end; }
        }
    }
    position = expect(&source, expect(&source, expect(&source, position, 41), 58), 1);
    if (position < 0) { return position; }
    if (foreign) { return expect(&source, position, 59); }
    return block(&source, position, 0);
}

function importDeclaration(source: &ByteBuffer, start: i32): i32 {
    let position = expect(&source, expect(&source, start, 123), 1);
    if (position < 0) { return position; }
    let next = nextToken(&source, position);
    while (next.kind == 44) {
        position = expect(&source, next.end, 1);
        if (position < 0) { return position; }
        next = nextToken(&source, position);
    }
    return expect(&source, expect(&source, expect(&source, expect(&source, position, 125), 215), 3), 59);
}

function structDeclaration(source: &ByteBuffer, start: i32): i32 {
    let position = expect(&source, expect(&source, start, 1), 123);
    if (position < 0) { return position; }
    let field = nextToken(&source, position);
    while (field.kind != 125) {
        position = expect(&source, expect(&source, expect(&source, expect(&source, position, 1), 58), 1), 59);
        if (position < 0) { return position; }
        field = nextToken(&source, position);
    }
    return field.end;
}

function declaration(source: &ByteBuffer, start: i32): i32 {
    let position = start;
    let first = nextToken(&source, position);
    if (first.kind == 211) { return importDeclaration(&source, first.end); }
    const exported = first.kind == 212;
    if (exported) {
        position = first.end;
        first = nextToken(&source, position);
    }
    if (first.kind == 216) { return structDeclaration(&source, first.end); }
    if (first.kind == 213) {
        const language = nextToken(&source, first.end);
        if (language.kind != 3 || language.end - language.start != 3
            || byteAt(source, language.start + 1) != 67) { return fail(language); }
        position = language.end;
        if (!exported) {
            position = expect(&source, position, 123);
            if (position < 0) { return position; }
            let member = nextToken(&source, position);
            while (member.kind != 125) {
                position = functionDeclaration(&source, position, true);
                if (position < 0) { return position; }
                member = nextToken(&source, position);
            }
            return member.end;
        }
        first = nextToken(&source, position);
    }
    if (first.kind == 214) { position = first.end; }
    return functionDeclaration(&source, position, false);
}

export function parseModule(source: &ByteBuffer): i32 {
    const invalid = invalidUtf8(&source);
    if (invalid >= 0) { return -invalid - 1; }
    let position = 0;
    let first = nextToken(&source, position);
    while (first.kind != 0) {
        position = declaration(&source, position);
        if (position < 0) { return position; }
        first = nextToken(&source, position);
    }
    return first.end;
}
