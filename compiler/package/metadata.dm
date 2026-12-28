import { appendRange } from "std/buffer";
import { decodeTomlString } from "std/toml";
import { byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE, truncateBytes } from "std/bytes";
import { isDigit } from "std/ascii";
import { validVersion, validRequirement, matchesRequirement } from "std/semver";
import { validUtf8Bytes } from "std/utf8";
import { readWord } from "../frontend/arena.dm";
import { MetadataToken, metadataToken, bareKey, keyCode } from "./metadata_tokens.dm";

export struct Validation {
    valid: bool;
    offset: i32;
}

function result(valid: bool, offset: i32): Validation { return Validation { valid: valid, offset: offset }; }

function flag(mask: i32, bit: i32): bool { return (mask / bit) % 2 == 1; }

function lineEnd(bytes: &ByteBuffer, pos: i32): i32 {
    const tail = metadataToken(&bytes, pos);
    if (tail.kind == 10 || tail.kind == 0) { return tail.end; }
    return -tail.start - 1;
}

function lower(byte: i32): bool { return byte >= 97 && byte <= 122; }

function validName(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    if (end <= begin || end - begin > 64 || !lower(byteAt(bytes, begin))) { return false; }
    let pos = begin + 1;
    while (pos < end) {
        const byte = byteAt(bytes, pos);
        if (!lower(byte) && !isDigit(byte) && byte != 45 && byte != 95) { return false; }
        pos = pos + 1;
    }
    return true;
}

function sameRange(left: &ByteBuffer, a: i32, size: i32, right: &ByteBuffer, b: i32, length: i32): bool {
    if (size != length) { return false; }
    let i = 0;
    while (i < size) {
        if (byteAt(left, a + i) != byteAt(right, b + i)) { return false; }
        i = i + 1;
    }
    return true;
}

function aliasIndex(bytes: &ByteBuffer, key: MetadataToken, aliases: &ByteBuffer): i32 {
    let i = 0;
    while (i < byteLength(aliases)) {
        if (sameRange(&bytes, key.start, key.end - key.start, &bytes, readWord(&aliases, i), readWord(&aliases, i + 4))) {
            return i;
        }
        i = i + 8;
    }
    return -1;
}

function addAlias(bytes: &ByteBuffer, key: MetadataToken, aliases: &mut ByteBuffer): bool {
    if (key.kind != 1 || !validName(&bytes, key.start, key.end) || byteLength(aliases) >= 1024 ||
        aliasIndex(&bytes, key, &aliases) >= 0) { return false; }
    pushI32LE(aliases, key.start);
    pushI32LE(aliases, key.end - key.start);
    return true;
}

function relativePath(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    if (end <= begin || end - begin > 4096 || byteAt(bytes, begin) == 47 || byteAt(bytes, end - 1) == 47) {
        return false;
    }
    let pos = begin;
    while (pos < end) {
        if (byteAt(bytes, pos) == 0) { return false; }
        pos = pos + 1;
    }
    return true;
}

function entryPath(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    return end - begin > 3 && relativePath(&bytes, begin, end) && byteAt(bytes, end - 3) == 46 &&
        byteAt(bytes, end - 2) == 100 && byteAt(bytes, end - 1) == 109;
}

struct KeyPath {
    count: i32;
    first: i32;
    middle: i32;
    lastStart: i32;
    lastEnd: i32;
    cursor: i32;
}

function decode(bytes: &ByteBuffer, item: MetadataToken, values: &mut ByteBuffer): MetadataToken {
    const start = byteLength(values);
    let ok = false;
    if (item.kind == 2 || item.kind == 4) { ok = decodeTomlString(&bytes, item.start, item.end, &mut values) >= 0; }
    else if (item.kind == 1) { ok = appendRange(&bytes, item.start, item.end, &mut values); }
    let kind = -1;
    if (ok) { kind = 1; }
    return MetadataToken { kind: kind, start: start, end: byteLength(values) };
}

function keyPath(bytes: &ByteBuffer, first: MetadataToken, values: &mut ByteBuffer): KeyPath {
    let value = MetadataToken { kind: -1, start: 0, end: 0 };
    if (first.kind != 4) { value = decode(&bytes, first, &mut values); }
    let count = 1;
    let a = 0;
    let b = 0;
    let cursor = first.end;
    while (value.kind == 1) {
        const dot = metadataToken(&bytes, cursor);
        if (dot.kind != 46) {
            return KeyPath { count: count, first: a, middle: b, lastStart: value.start, lastEnd: value.end, cursor: cursor };
        }
        if (count == 3) { break; }
        if (count == 1) { a = keyCode(&values, value); }
        b = value.start;
        const next = metadataToken(&bytes, dot.end);
        cursor = next.end;
        if (next.kind == 4) { break; }
        value = decode(&bytes, next, &mut values);
        count = count + 1;
    }
    return KeyPath { count: 0, first: 0, middle: 0, lastStart: 0, lastEnd: 0, cursor: cursor };
}

function dependencySlot(values: &ByteBuffer, alias: MetadataToken, mode: i32,
                         aliases: &mut ByteBuffer, modes: &mut ByteBuffer,
                         requirements: &mut ByteBuffer, locations: &mut ByteBuffer): i32 {
    const existing = aliasIndex(&values, alias, &aliases);
    if (existing >= 0) {
        if (mode == 3 && byteAt(modes, existing / 8) == 3) { return existing; }
        return -1;
    }
    if (!addAlias(&values, alias, &mut aliases)) { return -1; }
    pushByte(modes, mode);
    pushI32LE(requirements, 0);
    pushI32LE(requirements, 0);
    pushI32LE(locations, 0);
    pushI32LE(locations, 0);
    pushI32LE(locations, 0);
    return byteLength(aliases) - 8;
}

function dependencyField(values: &ByteBuffer, kind: i32, value: MetadataToken, slot: i32,
                          requirements: &mut ByteBuffer, locations: &mut ByteBuffer): bool {
    if (value.kind != 1) { return false; }
    const length = value.end - value.start;
    const loc = slot / 8 * 12;
    if (kind == 5 && readWord(&requirements, slot + 4) == 0 &&
        validRequirement(&values, value.start, value.end)) {
        setI32LE(requirements, slot, value.start);
        setI32LE(requirements, slot + 4, length);
        return true;
    }
    if (readWord(&locations, loc) == 0 &&
        ((kind == 8 && validName(&values, value.start, value.end)) ||
        ((kind == 6 || kind == 7) && relativePath(&values, value.start, value.end)))) {
        setI32LE(locations, loc, kind);
        setI32LE(locations, loc + 4, value.start);
        setI32LE(locations, loc + 8, length);
        return true;
    }
    return false;
}

function inlineDependency(bytes: &ByteBuffer, opening: MetadataToken, slot: i32, values: &mut ByteBuffer,
                          requirements: &mut ByteBuffer, locations: &mut ByteBuffer): i32 {
    if (opening.kind != 123) { return -opening.start - 1; }
    let pos = opening.end;
    while (true) {
        const key = metadataToken(&bytes, pos);
        if (key.kind != 1 && key.kind != 2) { return -key.start - 1; }
        const decoded = decode(&bytes, key, &mut values);
        const kind = keyCode(&values, decoded);
        const eq = metadataToken(&bytes, key.end);
        if (eq.kind != 61) { return -eq.start - 1; }
        const item = metadataToken(&bytes, eq.end);
        if (item.kind != 2 && item.kind != 4) { return -item.start - 1; }
        const value = decode(&bytes, item, &mut values);
        if (!dependencyField(&values, kind, value, slot, &mut requirements, &mut locations)) { return -key.start - 1; }
        const tail = metadataToken(&bytes, item.end);
        if (tail.kind == 125) { return tail.end; }
        if (tail.kind != 44) { return -tail.start - 1; }
        pos = tail.end;
    }
    return -1;
}

function packageField(values: &ByteBuffer, kind: i32, value: MetadataToken, fields: i32, identity: &mut ByteBuffer): i32 {
    if (value.kind != 1) { return 0; }
    let bit = 0;
    let slot = 0;
    if (kind == 3 && validName(&values, value.start, value.end)) { bit = 1; }
    if (kind == 4 && entryPath(&values, value.start, value.end)) { bit = 2; slot = 16; }
    if (kind == 5 && validVersion(&values, value.start, value.end)) { bit = 4; slot = 8; }
    if (bit == 0 || flag(fields, bit)) { return 0; }
    setI32LE(identity, slot, value.start);
    setI32LE(identity, slot + 4, value.end - value.start);
    return bit;
}

function completeDependencies(requirements: &ByteBuffer, locations: &ByteBuffer): bool {
    let slot = 0;
    while (slot < byteLength(requirements)) {
        const kind = readWord(&locations, slot / 8 * 12);
        if (kind == 0 || (kind != 6 && readWord(&requirements, slot + 4) == 0)) { return false; }
        slot = slot + 8;
    }
    return true;
}

export function validateManifest(bytes: &ByteBuffer, aliases: &mut ByteBuffer, identity: &mut ByteBuffer,
                                 requirements: &mut ByteBuffer, locations: &mut ByteBuffer, values: &mut ByteBuffer): Validation {
    if (!validUtf8Bytes(&bytes)) { return result(false, 0); }
    const modes = newBuffer();
    let pos = 0;
    let section = 0;
    let sections = 0;
    let dotted = 0;
    let fields = 0;
    let active = -1;
    while (true) {
        const key = metadataToken(&bytes, pos);
        if (key.kind == 0) {
            return result(flag(fields, 1) && flag(fields, 2) && completeDependencies(&requirements, &locations), key.start);
        }
        pos = key.end;
        if (key.kind == 91) {
            const table = metadataToken(&bytes, pos);
            const path = keyPath(&bytes, table, &mut values);
            const finalKey = MetadataToken { kind: 1, start: path.lastStart, end: path.lastEnd };
            const close = metadataToken(&bytes, path.cursor);
            if (close.kind != 93) { return result(false, close.start); }
            if (path.count == 2 && path.first == 2) {
                active = dependencySlot(&values, finalKey, 2, &mut aliases, &mut modes, &mut requirements, &mut locations);
                if (active < 0) { return result(false, table.start); }
                section = 3;
            } else {
                section = keyCode(&values, finalKey);
                if (path.count != 1 || section < 1 || section > 2 || flag(sections, section) || flag(dotted, section)) {
                    return result(false, table.start);
                }
                sections = sections + section;
            }
            pos = close.end;
        } else if (key.kind != 10) {
            const path = keyPath(&bytes, key, &mut values);
            const finalKey = MetadataToken { kind: 1, start: path.lastStart, end: path.lastEnd };
            const kind = keyCode(&values, finalKey);
            const eq = metadataToken(&bytes, path.cursor);
            if (path.count == 0 || eq.kind != 61) { return result(false, key.start); }
            const item = metadataToken(&bytes, eq.end);
            if ((section == 2 && path.count == 1) || (section == 0 && path.count == 2 && path.first == 2)) {
                if (section == 0 && !flag(dotted, 2)) { dotted = dotted + 2; }
                const slot = dependencySlot(&values, finalKey, 1, &mut aliases, &mut modes, &mut requirements, &mut locations);
                if (slot < 0) { return result(false, key.start); }
                pos = inlineDependency(&bytes, item, slot, &mut values, &mut requirements, &mut locations);
                if (pos < 0) { return result(false, -pos - 1); }
            } else {
                if (item.kind != 2 && item.kind != 4) { return result(false, item.start); }
                const value = decode(&bytes, item, &mut values);
                if ((section == 1 && path.count == 1) || (section == 0 && path.count == 2 && path.first == 1)) {
                    if (section == 0 && !flag(dotted, 1)) { dotted = dotted + 1; }
                    const bit = packageField(&values, kind, value, fields, &mut identity);
                    if (bit == 0) { return result(false, key.start); }
                    fields = fields + bit;
                } else {
                    let slot = -1;
                    if (section == 3 && path.count == 1) { slot = active; }
                    if ((section == 2 && path.count == 2) || (section == 0 && path.count == 3 && path.first == 2)) {
                        if (section == 0 && !flag(dotted, 2)) { dotted = dotted + 2; }
                        const alias = MetadataToken { kind: 1, start: path.middle, end: path.lastStart };
                        slot = dependencySlot(&values, alias, 3, &mut aliases, &mut modes, &mut requirements, &mut locations);
                    }
                    if (slot < 0 || !dependencyField(&values, kind, value, slot, &mut requirements, &mut locations)) {
                        return result(false, key.start);
                    }
                }
                pos = item.end;
            }
        }
        if (key.kind != 10) { pos = lineEnd(&bytes, pos); }
        if (pos < 0) { return result(false, -pos - 1); }
    }
    return result(false, pos);
}

function digest(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    if (end - begin != 64) { return false; }
    let pos = begin;
    while (pos < end) {
        const c = byteAt(bytes, pos);
        if (!isDigit(c) && !(c >= 97 && c <= 102)) { return false; }
        pos = pos + 1;
    }
    return true;
}

function packageId(bytes: &ByteBuffer, value: MetadataToken): i32 {
    if (value.kind != 1 || value.end - value.start > 3) { return -1; }
    if (value.end - value.start > 1 && byteAt(bytes, value.start) == 48) { return -1; }
    let pos = value.start;
    let id = 0;
    while (pos < value.end) {
        const c = byteAt(bytes, pos);
        if (!isDigit(c)) { return -1; }
        id = id * 10 + c - 48;
        pos = pos + 1;
    }
    if (id >= 128) { return -1; }
    return id;
}

// Traverse only from the root. Gray nodes identify active DFS frames.
function validGraph(nodes: &mut ByteBuffer, edges: &ByteBuffer): bool {
    const stack = newBuffer();
    let depth = 1;
    let visited = 0;
    pushI32LE(stack, 0);
    setI32LE(nodes, 8, 1);
    while (depth > 0) {
        const id = readWord(&stack, (depth - 1) * 4);
        const row = id * 12;
        const edge = readWord(&nodes, row);
        if (edge == readWord(&nodes, row + 4)) {
            setI32LE(nodes, row + 8, 2);
            visited = visited + 1;
            depth = depth - 1;
            truncateBytes(stack, depth * 4);
        } else {
            const target = readWord(&edges, edge);
            const next = target * 12;
            if (next >= byteLength(nodes) || readWord(&nodes, next + 8) == 1) { return false; }
            setI32LE(nodes, row, edge + 4);
            if (readWord(&nodes, next + 8) == 0) {
                setI32LE(nodes, next + 8, 1);
                pushI32LE(stack, target);
                depth = depth + 1;
            }
        }
    }
    return visited * 12 == byteLength(nodes);
}

function rootDependencies(lock: &ByteBuffer, locked: &ByteBuffer, manifest: &ByteBuffer,
                          declared: &ByteBuffer, requirements: &ByteBuffer, targets: &ByteBuffer,
                          versions: &ByteBuffer): bool {
    if (byteLength(locked) != byteLength(declared)) { return false; }
    let i = 0;
    while (i < byteLength(locked)) {
        let j = 0;
        while (j < byteLength(declared) &&
            !sameRange(&lock, readWord(&locked, i), readWord(&locked, i + 4),
            &manifest, readWord(&declared, j), readWord(&declared, j + 4))) { j = j + 8; }
        if (j == byteLength(declared)) { return false; }
        const count = readWord(&requirements, j + 4);
        if (count > 0) {
            const req = readWord(&requirements, j);
            const target = readWord(&targets, i / 2) * 8;
            const start = readWord(&versions, target);
            if (!matchesRequirement(&manifest, req, req + count, &lock,
                start, start + readWord(&versions, target + 4))) { return false; }
        }
        i = i + 8;
    }
    return true;
}

// Package count, 128 version ranges, then scoped alias records.
export function initLockPins(pins: &mut ByteBuffer): void {
    let i = 0;
    while (i < 257) { pushI32LE(pins, 0); i = i + 1; }
}

export function validateLock(bytes: &ByteBuffer, manifest: &ByteBuffer, declared: &ByteBuffer,
                             identity: &ByteBuffer, requirements: &ByteBuffer, hashes: &ByteBuffer, pins: &mut ByteBuffer): Validation {
    if (!validUtf8Bytes(&bytes)) { return result(false, 0); }
    const aliases = newBuffer();
    const nodes = newBuffer();
    const edges = newBuffer();
    const lockedRoot = newBuffer();
    const rootTargets = newBuffer();
    const versions = newBuffer();
    let pos = 0;
    let section = 0;
    let fields = 0;
    let header = false;
    while (true) {
        const key = metadataToken(&bytes, pos);
        pos = key.end;
        if (key.kind == 0) {
            if (section != 2 || (byteLength(hashes) > 64 && byteLength(hashes) / 64 != byteLength(nodes) / 12)) {
                return result(false, key.start);
            }
            setI32LE(pins, 0, byteLength(nodes) / 12);
            return result(validGraph(&mut nodes, &edges) &&
                rootDependencies(&bytes, &lockedRoot, &manifest, &declared, &requirements, &rootTargets, &versions), key.start);
        }
        if (key.kind == 91) {
            const table = metadataToken(&bytes, pos);
            if (table.kind == 91 && table.start == key.end) {
                if (!header || (section != 0 && section != 2) || byteLength(nodes) >= 1536) { return result(false, key.start); }
                const name = metadataToken(&bytes, table.end);
                const close = metadataToken(&bytes, name.end);
                const last = metadataToken(&bytes, close.end);
                if (keyCode(&bytes, name) != 1 || close.kind != 93 || last.kind != 93 || last.start != close.end) {
                    return result(false, name.start);
                }
                truncateBytes(aliases, 0);
                pushI32LE(versions, 0);
                pushI32LE(versions, 0);
                pushI32LE(nodes, byteLength(edges));
                pushI32LE(nodes, byteLength(edges));
                pushI32LE(nodes, 0);
                section = 1;
                fields = 0;
                pos = last.end;
            } else {
                const dot = metadataToken(&bytes, table.end);
                const name = metadataToken(&bytes, dot.end);
                const close = metadataToken(&bytes, name.end);
                if (section != 1 || !flag(fields, 1) || !flag(fields, 2) || keyCode(&bytes, table) != 1 ||
                    (flag(fields, 8) && !flag(fields, 4)) || dot.kind != 46 || keyCode(&bytes, name) != 2 || close.kind != 93) { return result(false, table.start); }
                if (byteLength(nodes) == 12 && flag(fields, 4) != (readWord(&identity, 12) > 0)) { return result(false, table.start); }
                section = 2;
                pos = close.end;
            }
        } else if (key.kind != 10) {
            const eq = metadataToken(&bytes, pos);
            if (eq.kind != 61) { return result(false, eq.start); }
            const value = metadataToken(&bytes, eq.end);
            const kind = keyCode(&bytes, key);
            if (section == 0) {
                if (header || kind != 5 || packageId(&bytes, value) != 1) { return result(false, key.start); }
                header = true;
            } else if (section == 2) {
                const id = packageId(&bytes, value);
                if (id < 0 || !addAlias(&bytes, bareKey(&bytes, key), &mut aliases)) { return result(false, key.start); }
                if (byteLength(nodes) == 12) {
                    const alias = bareKey(&bytes, key);
                    pushI32LE(lockedRoot, alias.start);
                    pushI32LE(lockedRoot, alias.end - alias.start);
                    pushI32LE(rootTargets, id);
                }
                const alias = bareKey(&bytes, key);
                pushI32LE(pins, byteLength(nodes) / 12 - 1);
                pushI32LE(pins, alias.start);
                pushI32LE(pins, alias.end - alias.start);
                pushI32LE(pins, id);
                pushI32LE(edges, id);
                setI32LE(nodes, byteLength(nodes) - 8, byteLength(edges));
            } else {
                if (value.kind != 2) { return result(false, value.start); }
                const begin = value.start + 1;
                const end = value.end - 1;
                let bit = 0;
                if (kind == 3 && validName(&bytes, begin, end)) { bit = 1; }
                if (kind == 9 && digest(&bytes, begin, end)) { bit = 2; }
                if (kind == 5 && validVersion(&bytes, begin, end)) { bit = 4; }
                if (kind == 10 && digest(&bytes, begin, end)) { bit = 8; }
                if (bit == 0 || flag(fields, bit)) { return result(false, key.start); }
                const hash = (byteLength(nodes) / 12 - 1) * 64;
                if (bit == 2 && hash < byteLength(hashes) &&
                    !sameRange(&bytes, begin, end - begin, &hashes, hash, 64)) { return result(false, begin); }
                if (byteLength(nodes) == 12 && (bit == 1 || bit == 4)) {
                    let index = 0;
                    if (bit == 4) { index = 8; }
                    if (!sameRange(&bytes, begin, end - begin, &manifest, readWord(&identity, index),
                        readWord(&identity, index + 4))) { return result(false, value.start); }
                }
                if (bit == 4) {
                    setI32LE(pins, byteLength(versions) - 4, begin);
                    setI32LE(pins, byteLength(versions), end - begin);
                    setI32LE(versions, byteLength(versions) - 8, begin);
                    setI32LE(versions, byteLength(versions) - 4, end - begin);
                }
                fields = fields + bit;
            }
            pos = value.end;
        }
        if (key.kind != 10) { pos = lineEnd(&bytes, pos); }
        if (pos < 0) { return result(false, -pos - 1); }
    }
    return result(false, pos);
}
