import { byteAt, byteLength } from "std/bytes";
import { readU32LE } from "std/binary";
import { appendRange } from "std/buffer";
import { readWord } from "./arena.dm";

function boundedWord(plan: &ByteBuffer, offset: i32): i32 {
    const word = readU32LE(&plan, offset);
    if (!word.valid || word.value > (byteLength(plan) as i64)) { return -1; }
    return word.value as i32;
}

function tableFits(plan: &ByteBuffer, start: i32, count: i32, size: i32): bool {
    return start >= 0 && count >= 0 && count <= (byteLength(plan) - start) / size;
}

function validRange(plan: &ByteBuffer, field: i32, limit: i32, path: bool): bool {
    const start = boundedWord(&plan, field);
    const length = boundedWord(&plan, field + 4);
    if (start < 12 || length <= 0 || length > limit || length > byteLength(plan) - start) {
        return false;
    }
    if (path && byteAt(plan, start) != 47) { return false; }
    let i = start;
    while (i < start + length) {
        if (byteAt(plan, i) == 0) { return false; }
        i = i + 1;
    }
    return true;
}

export function validPackagePlan(plan: &ByteBuffer): bool {
    if (byteLength(plan) < 12 || byteAt(plan, 0) != 68 || byteAt(plan, 1) != 80 ||
        byteAt(plan, 2) != 77 || byteAt(plan, 3) != 0 || boundedWord(&plan, 4) != 1) {
        return false;
    }
    const packages = boundedWord(&plan, 8);
    if (packages <= 0 || packages > 128 || !tableFits(&plan, 12, packages, 32)) { return false; }
    let id = 0;
    while (id < packages) {
        const record = 12 + id * 32;
        if (!validRange(&plan, record, 4096, true) || !validRange(&plan, record + 8, 4096, true)) { return false; }
        const aliases = boundedWord(&plan, record + 16);
        const aliasCount = boundedWord(&plan, record + 20);
        const files = boundedWord(&plan, record + 24);
        const fileCount = boundedWord(&plan, record + 28);
        if (aliasCount > 128 || fileCount > 4096 || !tableFits(&plan, aliases, aliasCount, 12)
            || !tableFits(&plan, files, fileCount, 8)) { return false; }
        let i = 0;
        while (i < aliasCount) {
            const alias = aliases + i * 12;
            const target = boundedWord(&plan, alias + 8);
            if (target < 0 || target >= packages || !validRange(&plan, alias, 64, false)) { return false; }
            i = i + 1;
        }
        i = 0;
        while (i < fileCount) {
            if (!validRange(&plan, files + i * 8, 4096, true)) { return false; }
            i = i + 1;
        }
        id = id + 1;
    }
    return true;
}

// The accessors below use the ranges validated by validPackagePlan.
function matchesBytes(plan: &ByteBuffer, offset: i32, bytes: &ByteBuffer, start: i32, length: i32): bool {
    let i = 0;
    while (i < length) {
        if (byteAt(plan, offset + i) != byteAt(bytes, start + i)) { return false; }
        i = i + 1;
    }
    return true;
}

export function packageSpecifier(source: &ByteBuffer, start: i32, end: i32): bool {
    return end - start >= 4 && byteAt(source, start) == 112 && byteAt(source, start + 1) == 107
        && byteAt(source, start + 2) == 103 && byteAt(source, start + 3) == 47;
}

export function packageTarget(plan: &ByteBuffer, owner: i32, source: &ByteBuffer, start: i32, end: i32): i32 {
    if (owner < 0 || byteLength(plan) == 0) { return -1; }
    const record = 12 + owner * 32;
    const table = readWord(&plan, record + 16);
    const count = readWord(&plan, record + 20);
    const length = end - start;
    let i = 0;
    while (i < count) {
        const item = table + i * 12;
        if (readWord(&plan, item + 4) == length && matchesBytes(&plan, readWord(&plan, item), &source, start, length)) {
            return readWord(&plan, item + 8);
        }
        i = i + 1;
    }
    return -1;
}

export function appendPackageEntry(plan: &ByteBuffer, id: i32, output: &mut ByteBuffer): bool {
    const record = 12 + id * 32;
    const start = readWord(&plan, record + 8);
    return appendRange(&plan, start, start + readWord(&plan, record + 12), &mut output);
}

function pathOwner(plan: &ByteBuffer, path: &ByteBuffer): i32 {
    const packages = readWord(&plan, 8);
    const length = byteLength(path);
    let id = 0;
    let best = -1;
    let longest = 0;
    while (id < packages) {
        const record = 12 + id * 32;
        const root = readWord(&plan, record);
        const size = readWord(&plan, record + 4);
        if (size > longest && size <= length
            && (size == 1 || size == length || byteAt(path, size) == 47)
            && matchesBytes(&plan, root, &path, 0, size)) {
            best = id;
            longest = size;
        }
        id = id + 1;
    }
    return best;
}

export function packageAllows(plan: &ByteBuffer, path: &ByteBuffer, owner: i32): bool {
    if (owner < 0 || byteLength(plan) == 0) { return true; }
    const length = byteLength(path);
    if (length < 3 || byteAt(path, length - 3) != 46 ||
        byteAt(path, length - 2) != 100 || byteAt(path, length - 1) != 109 ||
        pathOwner(&plan, &path) != owner) { return false; }
    const record = 12 + owner * 32;
    const count = readWord(&plan, record + 28);
    if (count == 0) { return true; }
    const files = readWord(&plan, record + 24);
    let i = 0;
    while (i < count) {
        const item = files + i * 8;
        if (readWord(&plan, item + 4) == length && matchesBytes(&plan, readWord(&plan, item), &path, 0, length)) {
            return true;
        }
        i = i + 1;
    }
    return false;
}
