import { byteAt, byteLength, pushByte } from "std/bytes";
import { appendBytes } from "std/buffer";

export struct PathRange {
    begin: i32;
    end: i32;
}

// POSIX-style lexical components. These helpers do not query the filesystem.
export function basenameRange(path: &ByteBuffer): PathRange {
    let end = byteLength(path);
    while (end > 0 && byteAt(path, end - 1) == 47) { end = end - 1; }
    let begin = end;
    while (begin > 0 && byteAt(path, begin - 1) != 47) { begin = begin - 1; }
    return PathRange { begin: begin, end: end };
}

// Return the byte length through the final slash, or zero when absent.
// The prefix can be copied directly before a sibling path component.
export function directoryPrefixLength(path: &ByteBuffer): i32 {
    let end = byteLength(path);
    while (end > 0 && byteAt(path, end - 1) != 47) { end = end - 1; }
    return end;
}

// Return the lexical parent range. A leaf without a parent yields an
// empty range. An absolute path with no other parent yields the root.
export function parentRange(path: &ByteBuffer): PathRange {
    const base = basenameRange(&path);
    let end = base.begin;
    while (end > 0 && byteAt(path, end - 1) == 47) { end = end - 1; }
    if (end == 0 && byteLength(path) > 0 && byteAt(path, 0) == 47) { end = 1; }
    return PathRange { begin: 0, end: end };
}

export function extensionRange(path: &ByteBuffer): PathRange {
    const base = basenameRange(&path);
    let dot = base.end - 1;
    while (dot > base.begin && byteAt(path, dot) != 46) { dot = dot - 1; }
    if (dot <= base.begin || dot + 1 >= base.end) {
        return PathRange { begin: base.end, end: base.end };
    }
    return PathRange { begin: dot + 1, end: base.end };
}

// Append one component to an existing path. Failure leaves it unchanged.
export function appendComponent(component: &ByteBuffer, path: &mut ByteBuffer): bool {
    const size = byteLength(component);
    if (size == 0 || (size == 1 && byteAt(component, 0) == 46)
        || (size == 2 && byteAt(component, 0) == 46 && byteAt(component, 1) == 46)) { return false; }
    let i = 0;
    while (i < size) {
        const byte = byteAt(component, i);
        if (byte == 0 || byte == 47) { return false; }
        i = i + 1;
    }
    const length = byteLength(path);
    const separator = length > 0 && byteAt(path, length - 1) != 47;
    let reserve = size;
    if (separator) { reserve = reserve + 1; }
    if (reserve > 1048576 - length) { return false; }
    if (separator) { pushByte(path, 47); }
    return appendBytes(&component, &mut path);
}
