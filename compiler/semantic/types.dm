import { byteAt, byteLength, newBuffer, pushI32LE, setI32LE } from "std/bytes";
import { readWord, readNode, previous } from "../frontend/arena.dm";
import { Token, nextToken } from "../frontend/tokens.dm";
import { moduleAt, moduleCount } from "../frontend/modules.dm";

export function scalarType(source: &ByteBuffer, start: i32, end: i32): i32 {
    const length = end - start;
    if (length == 3 && byteAt(source, start) == 105) {
        const first = byteAt(source, start + 1);
        const second = byteAt(source, start + 2);
        if (first == 51 && second == 50) { return 2; }
        if (first == 54 && second == 52) { return 3; }
    }
    if (length == 4 && byteAt(source, start + 3) == 108
        && byteAt(source, start + 1) == 111 && byteAt(source, start + 2) == 111
        && byteAt(source, start) == 98) { return 1; }
    if (length == 4 && byteAt(source, start) == 118 && byteAt(source, start + 1) == 111
        && byteAt(source, start + 2) == 105 && byteAt(source, start + 3) == 100) { return 0; }
    if (length == 5 && byteAt(source, start) == 99 && byteAt(source, start + 1) == 95
        && byteAt(source, start + 2) == 105 && byteAt(source, start + 3) == 110
        && byteAt(source, start + 4) == 116) { return 2; }
    return -1;
}

export function integer(type: i32): bool {
    return type == 2 || type == 3;
}

export struct IntegerLiteral {
    valid: bool;
    value: i64;
}

export function literal(source: &ByteBuffer, start: i32, end: i32, type: i32, negative: bool): IntegerLiteral {
    let lower: i64 = -9223372036854775807;
    if (type == 2) { lower = -2147483647; }
    if (negative) { lower = lower - 1; }
    let value: i64 = 0;
    let position = start;
    while (position < end) {
        const digit = (byteAt(source, position) - 48) as i64;
        if (value < lower / 10) { return IntegerLiteral { valid: false, value: 0 }; }
        value = value * 10;
        if (value < lower + digit) { return IntegerLiteral { valid: false, value: 0 }; }
        value = value - digit;
        position = position + 1;
    }
    if (!negative) { value = -value; }
    return IntegerLiteral { valid: true, value: value };
}

function sameName(source: &ByteBuffer, start: i32, end: i32, other: i32, length: i32): bool {
    if (end - start != length) { return false; }
    let i = 0;
    while (i < length) {
        if (byteAt(source, start + i) != byteAt(source, other + i)) { return false; }
        i = i + 1;
    }
    return true;
}

function findLayout(source: &ByteBuffer, layouts: &ByteBuffer, module: i32, start: i32, end: i32): i32 {
    let offset = 0;
    while (offset < byteLength(layouts)) {
        if (readWord(&layouts, offset) == module
            && sameName(&source, start, end, readWord(&layouts, offset + 4), readWord(&layouts, offset + 8))) {
            return offset;
        }
        offset = offset + 24 + 12 * readWord(&layouts, offset + 16);
    }
    return -1;
}

export function exportsType(source: &ByteBuffer, layouts: &ByteBuffer, module: i32, start: i32, end: i32): bool {
    const offset = findLayout(&source, &layouts, module, start, end);
    return offset >= 0 && readWord(&layouts, offset + 12) == 1;
}

export function ownerType(type: i32): bool { return type == 2000001 || type == 2000002 || type == 2000006; }
export function bufferType(type: i32): bool { return type == 2000002 || type == 2000003 || type == 2000004; }
export function writableBuffer(type: i32): bool { return type == 2000002 || type == 2000004; }
export function borrowType(type: i32): bool { return type == 2000003 || type == 2000004; }
export function aggregate(type: i32): bool { return type >= 4 && type < 2000000; }

export function byteBufferName(source: &ByteBuffer, start: i32, end: i32): bool {
    return end - start == 10
        && byteAt(source, start) == 66 && byteAt(source, start + 1) == 121
        && byteAt(source, start + 2) == 116 && byteAt(source, start + 3) == 101
        && byteAt(source, start + 4) == 66 && byteAt(source, start + 5) == 117
        && byteAt(source, start + 6) == 102 && byteAt(source, start + 7) == 102
        && byteAt(source, start + 8) == 101 && byteAt(source, start + 9) == 114;
}

function borrow(source: &ByteBuffer, start: i32, end: i32): i32 {
    const marker = nextToken(&source, start);
    if (marker.kind != 38) { return -1; }
    let name = nextToken(&source, marker.end);
    let exclusive = false;
    if (name.end - name.start == 3 && byteAt(source, name.start) == 109
        && byteAt(source, name.start + 1) == 117 && byteAt(source, name.start + 2) == 116) {
        name = nextToken(&source, name.end);
        exclusive = true;
    }
    if (name.end != end || !byteBufferName(&source, name.start, end)) { return -1; }
    if (exclusive) { return 2000004; }
    return 2000003;
}

export function knownType(source: &ByteBuffer, layouts: &ByteBuffer, module: i32, start: i32, end: i32): i32 {
    const primitive = scalarType(&source, start, end);
    if (primitive >= 0) { return primitive; }
    if (end - start == 5 && byteAt(source, start) == 105 && byteAt(source, start + 1) == 51
        && byteAt(source, start + 2) == 50 && byteAt(source, start + 3) == 120
        && byteAt(source, start + 4) == 52) { return 2000005; }
    if (byteAt(source, start) == 38) { return borrow(&source, start, end); }
    const offset = findLayout(&source, &layouts, module, start, end);
    if (offset < 0) { return -1; }
    return readWord(&layouts, offset + 20) + 4;
}

export function typeWidth(layouts: &ByteBuffer, type: i32): i32 {
    if (type == 2000005) { return 4; }
    if (aggregate(type)) { return readWord(&layouts, type - 4 + 16); }
    if (type == 0) { return 0; }
    return 1;
}

export function fieldType(layouts: &ByteBuffer, type: i32, index: i32): i32 {
    if (type == 2000005) { return 2; }
    if (type >= 2000000) { return type - 1999997; }
    if (!aggregate(type)) { return type; }
    return readWord(&layouts, type - 4 + 24 + index * 12 + 8);
}

export function fieldIndex(source: &ByteBuffer, layouts: &ByteBuffer, type: i32, name: Token): i32 {
    if (!aggregate(type)) { return -1; }
    let i = 0;
    const width = typeWidth(&layouts, type);
    while (i < width) {
        const row = type - 4 + 24 + i * 12;
        if (sameName(&source, name.start, name.end, readWord(&layouts, row), readWord(&layouts, row + 4))) {
            return i;
        }
        i = i + 1;
    }
    return -1;
}

export function collectLayouts(source: &ByteBuffer, arena: &ByteBuffer, modules: &ByteBuffer,
                               edges: &ByteBuffer, layouts: &mut ByteBuffer): bool {
    let module = 0;
    while (module < moduleCount(&modules)) {
        const root = moduleAt(&modules, module).root;
        let remaining = readNode(&arena, root).children;
        let index = root - 1;
        while (remaining > 0) {
            const node = readNode(&arena, index);
            if (node.kind == 216) {
                let keyword = nextToken(&source, node.start);
                const exported = keyword.kind == 212;
                if (exported) { keyword = nextToken(&source, keyword.end); }
                const name = nextToken(&source, keyword.end);
                if (knownType(&source, &layouts, module, name.start, name.end) >= 0 ||
                    node.children < 1 || node.children > 64) { return false; }

                const reversed = newBuffer();
                let child = index - 1;
                let fields = node.children;
                while (fields > 0) {
                    pushI32LE(reversed, child);
                    child = previous(&arena, child);
                    fields = fields - 1;
                }

                const offset = byteLength(layouts);
                pushI32LE(layouts, module);
                pushI32LE(layouts, name.start);
                pushI32LE(layouts, name.end - name.start);
                if (exported) { pushI32LE(layouts, 1); } else { pushI32LE(layouts, 0); }
                // During collection, field lookup only sees the initialized prefix.
                pushI32LE(layouts, 0);
                pushI32LE(layouts, offset);
                fields = node.children;
                while (fields > 0) {
                    fields = fields - 1;
                    child = readWord(&reversed, fields * 4);
                    const field = readNode(&arena, child);
                    const name = nextToken(&source, field.start);
                    const type = readNode(&arena, child - 1);
                    const tag = scalarType(&source, type.start, type.end);
                    if (tag <= 0 || fieldIndex(&source, &layouts, offset + 4, name) >= 0) {
                        return false;
                    }
                    pushI32LE(layouts, name.start);
                    pushI32LE(layouts, name.end - name.start);
                    pushI32LE(layouts, tag);
                    setI32LE(layouts, offset + 16, node.children - fields);
                }
            }
            index = previous(&arena, index);
            remaining = remaining - 1;
        }
        module = module + 1;
    }
    let edge = 0;
    while (edge < byteLength(edges)) {
        const importer = readWord(&edges, edge);
        const target = readWord(&edges, edge + 4);
        const declaration = readWord(&edges, edge + 8);
        let index = declaration - readNode(&arena, declaration).children;
        while (index < declaration - 1) {
            const name = readNode(&arena, index);
            const offset = findLayout(&source, &layouts, target, name.start, name.end);
            if (offset >= 0 && readWord(&layouts, offset + 12) == 1) {
                if (knownType(&source, &layouts, importer, name.start, name.end) >= 0) { return false; }
                pushI32LE(layouts, importer);
                pushI32LE(layouts, name.start);
                pushI32LE(layouts, name.end - name.start);
                pushI32LE(layouts, 0);
                pushI32LE(layouts, 0);
                pushI32LE(layouts, offset);
            }
            index = index + 1;
        }
        edge = edge + 12;
    }
    return true;
}
