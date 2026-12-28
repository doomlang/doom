import { pushI32LE, byteAt, byteLength } from "std/bytes";

// Negative offsets through -1048577 are reserved for source errors.
export function syntaxArenaLimit(result: i32): bool {
    return result == -1048578;
}

// Return the next source cursor. An existing error or a full arena leaves the
// output unchanged, so callers can forward the result directly.
export function appendNode(output: &mut ByteBuffer, kind: i32, start: i32, end: i32, children: i32): i32 {
    if (end < 0) { return end; }
    if (byteLength(output) > 1048560) { return -1048578; }
    pushI32LE(output, kind);
    pushI32LE(output, start);
    pushI32LE(output, end);
    pushI32LE(output, children);
    return end;
}

export struct SyntaxNode {
    kind: i32;
    start: i32;
    end: i32;
    children: i32;
}

export function readWord(arena: &ByteBuffer, offset: i32): i32 {
    // All four fields in an in-memory syntax record are nonnegative i32s.
    return byteAt(arena, offset) + byteAt(arena, offset + 1) * 256
        + byteAt(arena, offset + 2) * 65536 + byteAt(arena, offset + 3) * 16777216;
}

export function readNode(arena: &ByteBuffer, index: i32): SyntaxNode {
    const offset = index * 16;
    return SyntaxNode {
        kind: readWord(&arena, offset),
        start: readWord(&arena, offset + 4),
        end: readWord(&arena, offset + 8),
        children: readWord(&arena, offset + 12),
    };
}

export function ungroup(arena: &ByteBuffer, root: i32): i32 {
    let index = root;
    while (readNode(&arena, index).kind == 316) { index = index - 1; }
    return index;
}

export function previous(arena: &ByteBuffer, last: i32): i32 {
    let count = 1;
    let index = last;
    while (count > 0) {
        const node = readNode(&arena, index);
        count = count - 1 + node.children;
        index = index - 1;
    }
    return index;
}
