import { byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE, truncateBytes } from "std/bytes";
import { appendBytes, appendRange, bytesEqual } from "std/buffer";
import { directoryEntry, listDirectory } from "std/files";
import { appendComponent } from "std/path";
import { appendChecksumBytes, appendChecksumFile, appendStreamSha256Hex } from "std/checksum";
import { readWord } from "../frontend/arena.dm";

function named(bytes: &ByteBuffer, begin: i32, end: i32, length: i32, packed: i64): bool {
    if (end - begin != length) { return false; }
    let i = begin;
    let value: i64 = 0;
    while (i < end) {
        const c = byteAt(bytes, i);
        if (c > 127) { return false; }
        value = value * 128 + (c as i64);
        i = i + 1;
    }
    return value == packed;
}

function manifestName(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    return end - begin == 9 && named(&bytes, begin, begin + 8, 8, 56787021793671149) && byteAt(bytes, end - 1) == 108;
}

// Compare path components, with a shorter component preceding its extensions.
function before(paths: &ByteBuffer, a: i32, al: i32, b: i32, bl: i32): bool {
    let i = 0;
    while (i < al && i < bl) {
        const left = byteAt(paths, a + i);
        const right = byteAt(paths, b + i);
        if (left != right) { return left == 47 || (right != 47 && left < right); }
        i = i + 1;
    }
    return al < bl;
}

function remember(paths: &mut ByteBuffer, files: &mut ByteBuffer, path: &ByteBuffer): bool {
    const start = byteLength(paths);
    const length = byteLength(path);
    if (!appendBytes(&path, &mut paths)) { return false; }
    let pos = byteLength(files);
    pushI32LE(files, start);
    pushI32LE(files, length);
    while (pos > 0) {
        const prior = readWord(&files, pos - 8);
        const size = readWord(&files, pos - 4);
        if (!before(&paths, start, length, prior, size)) { break; }
        setI32LE(files, pos, prior);
        setI32LE(files, pos + 4, size);
        pos = pos - 8;
    }
    setI32LE(files, pos, start);
    setI32LE(files, pos + 4, length);
    return true;
}

function collect(root: &ByteBuffer, relative: &ByteBuffer, paths: &mut ByteBuffer,
                 files: &mut ByteBuffer, depth: i32, budget: i32): i32 {
    if (depth > 64 || budget < 0) { return -1; }
    const absolute = newBuffer();
    appendBytes(&root, &mut absolute);
    if (byteLength(relative) > 0) {
        if (byteAt(absolute, byteLength(absolute) - 1) != 47) { pushByte(absolute, 47); }
        if (!appendBytes(&relative, &mut absolute)) { return -1; }
    }
    const entries = newBuffer();
    if (listDirectory(&absolute, &mut entries) != 0) { return -1; }
    let pos = 0;
    let left = budget;
    const child = newBuffer();
    const leaf = newBuffer();
    while (pos < byteLength(entries)) {
        const entry = directoryEntry(&entries, pos);
        if (entry.kind == 0 || left == 0) { return -1; }
        left = left - 1;
        pos = entry.end;
        if (byteAt(entries, entry.begin) == 46 || named(&entries, entry.begin, entry.end, 6, 4012008665844)) { continue; }
        if (entry.kind == 3) { return -1; }
        const file = (depth == 0 && manifestName(&entries, entry.begin, entry.end));
        const source = entry.end - entry.begin > 3 && byteAt(entries, entry.end - 3) == 46 &&
            byteAt(entries, entry.end - 2) == 100 && byteAt(entries, entry.end - 1) == 109;
        if (entry.kind == 2 || source || file) {
            truncateBytes(child, 0);
            truncateBytes(leaf, 0);
            if (!appendBytes(&relative, &mut child) || !appendRange(&entries, entry.begin, entry.end, &mut leaf) ||
                !appendComponent(&leaf, &mut child)) { return -1; }
            if (entry.kind == 2) {
                left = collect(&root, &child, &mut paths, &mut files, depth + 1, left);
                if (left < 0) { return -1; }
            } else if (entry.kind != 1 || !remember(&mut paths, &mut files, &child)) { return -1; }
        }
    }
    return left;
}

export function registrySnapshot(root: &ByteBuffer, paths: &mut ByteBuffer, files: &mut ByteBuffer,
                                 output: &mut ByteBuffer): bool {
    if (byteLength(root) == 0 || byteLength(root) > 4096) { return false; }
    const empty = newBuffer();
    if (collect(&root, &empty, &mut paths, &mut files, 0, 4096) < 0) { return false; }
    const parts = newBuffer();
    const prefix = newBuffer();
    const domain = [68, 79, 79, 77, 32, 114, 101, 103, 105, 115, 116, 114, 121, 32, 114, 101, 108, 101, 97, 115, 101, 32, 118, 49];
    let i = 0;
    while (i < domain.length) { pushByte(prefix, domain[i]); i = i + 1; }
    if (!appendChecksumBytes(&prefix, 0, byteLength(prefix), &mut parts)) { return false; }
    const path = newBuffer();
    let pos = 0;
    let manifest = false;
    while (pos < byteLength(files)) {
        const start = readWord(&files, pos);
        const size = readWord(&files, pos + 4);
        if (manifestName(&paths, start, start + size)) { manifest = true; }
        truncateBytes(path, 0);
        appendBytes(&root, &mut path);
        if (byteAt(path, byteLength(path) - 1) != 47) { pushByte(path, 47); }
        if (!appendRange(&paths, start, start + size, &mut path)) { return false; }
        truncateBytes(prefix, 0);
        pushI32LE(prefix, size);
        pushI32LE(prefix, 0);
        if (!appendChecksumBytes(&prefix, 0, 8, &mut parts) ||
            !appendChecksumBytes(&paths, start, start + size, &mut parts) ||
            !appendChecksumFile(&path, true, &mut parts)) { return false; }
        pos = pos + 8;
    }
    return manifest && appendStreamSha256Hex(&parts, &mut output);
}

export function registryDigest(root: &ByteBuffer, output: &mut ByteBuffer): bool {
    const paths = newBuffer();
    const files = newBuffer();
    return registrySnapshot(&root, &mut paths, &mut files, &mut output);
}

export function verifyRegistry(root: &ByteBuffer, expected: &ByteBuffer): bool {
    const actual = newBuffer();
    return byteLength(expected) == 64 && registryDigest(&root, &mut actual) && bytesEqual(&expected, &actual);
}
