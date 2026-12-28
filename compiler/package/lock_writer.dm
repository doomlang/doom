import { validPackagePlan, appendPackageEntry, packageAllows } from "../frontend/package_plan.dm";
import { directoryEntry, listDirectory } from "std/files";
import { basenameRange, extensionRange } from "std/path";
import { byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE, truncateBytes } from "std/bytes";
import { tryCanonicalPath, tryReadFile } from "std/fs";
import { appendBytes, appendRange, bytesEqual, repeatByte, startsWithBytes } from "std/buffer";
import { appendSha256Hex } from "std/checksum";
import { appendI32 } from "std/num";
import { matchesRequirement } from "std/semver";
import { readWord } from "../frontend/arena.dm";
import { validateManifest, validateLock, initLockPins } from "./metadata.dm";
import { discoverVersion } from "./discovery.dm";
import { registrySnapshot } from "./registry.dm";

function slash(output: &mut ByteBuffer): void {
    if (byteLength(output) > 0 && byteAt(output, byteLength(output) - 1) != 47) { pushByte(output, 47); }
}

function before(bytes: &ByteBuffer, a: i32, al: i32, b: i32, bl: i32): bool {
    let i = 0;
    while (i < al && i < bl) {
        const first = byteAt(bytes, a + i);
        const second = byteAt(bytes, b + i);
        if (first != second) { return first < second; }
        i = i + 1;
    }
    return al < bl;
}

function orderAliases(bytes: &ByteBuffer, aliases: &ByteBuffer, order: &mut ByteBuffer): void {
    let index = 0;
    while (index < byteLength(aliases)) {
        let pos = byteLength(order);
        pushI32LE(order, index);
        while (pos > 0) {
            const prior = readWord(&order, pos - 4);
            if (!before(&bytes, readWord(&aliases, index), readWord(&aliases, index + 4),
                readWord(&aliases, prior), readWord(&aliases, prior + 4))) { break; }
            setI32LE(order, pos, prior);
            pos = pos - 4;
        }
        setI32LE(order, pos, index);
        index = index + 8;
    }
}

function addLiteral(kind: i32, out: &mut ByteBuffer): void {
    if (kind == 0) {
        const chars = [100, 111, 111, 109, 46, 116, 111, 109, 108];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 1) {
        const chars = [10, 91, 91, 112, 97, 99, 107, 97, 103, 101, 93, 93, 10, 110, 97, 109, 101, 32, 61, 32, 34];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 2) {
        const chars = [109, 97, 110, 105, 102, 101, 115, 116, 95, 115, 104, 97, 50, 53, 54, 32, 61, 32, 34];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 3) {
        const chars = [118, 101, 114, 115, 105, 111, 110, 32, 61, 32, 34];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 4) {
        const chars = [114, 101, 108, 101, 97, 115, 101, 95, 115, 104, 97, 50, 53, 54, 32, 61, 32, 34];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 5) {
        const chars = [10, 91, 112, 97, 99, 107, 97, 103, 101, 46, 100, 101, 112, 101, 110, 100, 101, 110, 99, 105, 101, 115, 93, 10];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 6) {
        const chars = [32, 61, 32];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
    if (kind == 7) {
        const chars = [118, 101, 114, 115, 105, 111, 110, 32, 61, 32, 49, 10];
        let i = 0;
        while (i < chars.length) { pushByte(out, chars[i]); i = i + 1; }
    }
}

function quoted(kind: i32, text: &ByteBuffer, start: i32, end: i32, out: &mut ByteBuffer): void {
    addLiteral(kind, &mut out);
    appendRange(&text, start, end, &mut out);
    pushByte(out, 34);
    pushByte(out, 10);
}

function regularSource(path: &ByteBuffer): bool {
    const extension = extensionRange(&path);
    if (extension.end - extension.begin != 2 || byteAt(path, extension.begin) != 100 ||
        byteAt(path, extension.begin + 1) != 109) { return false; }
    const base = basenameRange(&path);
    const parent = newBuffer();
    appendRange(&path, 0, base.begin, &mut parent);
    const entries = newBuffer();
    if (listDirectory(&parent, &mut entries) != 0) { return false; }
    const name = newBuffer();
    const found = newBuffer();
    appendRange(&path, base.begin, base.end, &mut name);
    let pos = 0;
    while (pos < byteLength(entries)) {
        const entry = directoryEntry(&entries, pos);
        if (entry.kind == 0) { return false; }
        if (entry.kind == 1 && entry.end - entry.begin == byteLength(name)) {
            truncateBytes(found, 0);
            appendRange(&entries, entry.begin, entry.end, &mut found);
            if (bytesEqual(&name, &found)) { return true; }
        }
        pos = entry.end;
    }
    return false;
}

function lockedTarget(lock: &ByteBuffer, pins: &ByteBuffer, owner: i32,
                      alias: &ByteBuffer): i32 {
    const name = newBuffer();
    let pos = 1028;
    while (pos < byteLength(pins)) {
        if (readWord(&pins, pos) == owner && readWord(&pins, pos + 8) == byteLength(alias)) {
            const start = readWord(&pins, pos + 4);
            truncateBytes(name, 0);
            appendRange(&lock, start, start + byteLength(alias), &mut name);
            if (bytesEqual(&name, &alias)) { return readWord(&pins, pos + 12); }
        }
        pos = pos + 16;
    }
    return -1;
}

function planString(plan: &mut ByteBuffer, field: i32, text: &ByteBuffer, start: i32, end: i32): bool {
    const offset = byteLength(plan);
    if (!appendRange(&text, start, end, &mut plan)) { return false; }
    setI32LE(plan, field, offset);
    setI32LE(plan, field + 4, end - start);
    return true;
}

function planRelease(plan: &mut ByteBuffer, row: i32, root: &ByteBuffer,
                     paths: &ByteBuffer, files: &ByteBuffer): bool {
    const table = byteLength(plan);
    if (!repeatByte(0, byteLength(files), &mut plan)) { return false; }
    setI32LE(plan, row + 24, table);
    setI32LE(plan, row + 28, byteLength(files) / 8);
    const path = newBuffer();
    let pos = 0;
    while (pos < byteLength(files)) {
        const begin = readWord(&files, pos);
        truncateBytes(path, 0);
        appendBytes(&root, &mut path);
        slash(&mut path);
        if (!appendRange(&paths, begin, begin + readWord(&files, pos + 4), &mut path) ||
            !planString(&mut plan, table + pos, &path, 0, byteLength(path))) { return false; }
        pos = pos + 8;
    }
    return true;
}

function childPath(root: &ByteBuffer, registry: &ByteBuffer, manifest: &ByteBuffer, location: i32,
                   locations: &ByteBuffer, req: &ByteBuffer, path: &mut ByteBuffer,
                   expected: &mut ByteBuffer): bool {
    const kind = readWord(&locations, location);
    const start = readWord(&locations, location + 4);
    if (kind == 8) {
        if (byteLength(registry) == 0) { return false; }
        appendBytes(&registry, &mut path);
    } else { appendBytes(&root, &mut path); }
    slash(&mut path);
    if (!appendRange(&manifest, start, start + readWord(&locations, location + 8), &mut path)) { return false; }
    if (kind != 6) {
        if (byteLength(expected) == 0 && discoverVersion(&path, &req, &mut expected) != 0) { return false; }
        slash(&mut path);
        if (!appendBytes(&expected, &mut path)) { return false; }
    }
    return true;
}

// The compact rows store path, rendered record, and registry/visit state.
function visit(input: &ByteBuffer, registry: &ByteBuffer, expected: &ByteBuffer, req: &ByteBuffer,
               registryName: &ByteBuffer, paths: &mut ByteBuffer, rows: &mut ByteBuffer,
               records: &mut ByteBuffer, depth: i32, lock: &ByteBuffer, pins: &ByteBuffer, plan: &mut ByteBuffer): i32 {
    if (depth >= 48) { return -1; }
    const root = newBuffer();
    if (tryCanonicalPath(input, root) != 0) { return -1; }
    if (byteLength(registryName) > 0 && !bytesEqual(&input, &root)) { return -1; }
    const manifestPath = newBuffer();
    appendBytes(&root, &mut manifestPath);
    slash(&mut manifestPath);
    addLiteral(0, &mut manifestPath);
    const manifest = newBuffer();
    if (tryReadFile(manifestPath, 1048576, manifest) != 0) { return -1; }
    const aliases = newBuffer();
    const identity = newBuffer();
    const requirements = newBuffer();
    const locations = newBuffer();
    const values = newBuffer();
    repeatByte(0, 24, &mut identity);
    if (!validateManifest(&manifest, &mut aliases, &mut identity, &mut requirements, &mut locations, &mut values).valid) { return -1; }
    const name = newBuffer();
    const nameStart = readWord(&identity, 0);
    appendRange(&values, nameStart, nameStart + readWord(&identity, 4), &mut name);
    const version = newBuffer();
    const verStart = readWord(&identity, 8);
    appendRange(&values, verStart, verStart + readWord(&identity, 12), &mut version);
    if (byteLength(expected) > 0 && !bytesEqual(&expected, &version)) { return -1; }
    if (byteLength(req) > 0 && !matchesRequirement(&req, 0, byteLength(req), &version, 0, byteLength(version))) { return -1; }
    let isRegistry = 0;
    if (byteLength(registryName) > 0) {
        if (!bytesEqual(&registryName, &name) || byteLength(version) == 0) { return -1; }
        isRegistry = 1;
    }
    let row = 0;
    const saved = newBuffer();
    while (row < byteLength(rows)) {
        const start = readWord(&rows, row);
        const size = readWord(&rows, row + 4);
        truncateBytes(saved, 0);
        appendRange(&paths, start, start + size, &mut saved);
        if (bytesEqual(&saved, &root)) {
            if (readWord(&rows, row + 16) != isRegistry || readWord(&rows, row + 20) == 0) { return -1; }
            return row / 24;
        }
        row = row + 24;
    }
    if (row >= 128 * 24) { return -1; }
    pushI32LE(rows, byteLength(paths));
    pushI32LE(rows, byteLength(root));
    pushI32LE(rows, 0);
    pushI32LE(rows, 0);
    pushI32LE(rows, isRegistry);
    pushI32LE(rows, 0);
    if (!appendBytes(&root, &mut paths)) { return -1; }

    const entry = newBuffer();
    appendBytes(&root, &mut entry);
    slash(&mut entry);
    const prefix = newBuffer();
    appendBytes(&entry, &mut prefix);
    const entryStart = readWord(&identity, 16);
    if (!appendRange(&values, entryStart, entryStart + readWord(&identity, 20), &mut entry)) { return -1; }
    const canonicalEntry = newBuffer();
    if (tryCanonicalPath(entry, canonicalEntry) != 0 || !startsWithBytes(&canonicalEntry, &prefix) ||
        !regularSource(&canonicalEntry)) { return -1; }

    const planning = byteLength(plan) > 0;
    const locked = byteLength(lock) > 0;
    const planRow = 12 + row / 24 * 32;
    let aliasTable = 0;
    if (planning) {
        if (row / 24 >= readWord(&plan, 8) ||
            !planString(&mut plan, planRow, &root, 0, byteLength(root)) ||
            !planString(&mut plan, planRow + 8, &canonicalEntry, 0, byteLength(canonicalEntry))) { return -1; }
        aliasTable = byteLength(plan);
        if (!repeatByte(0, byteLength(aliases) / 8 * 12, &mut plan)) { return -1; }
        setI32LE(plan, planRow + 16, aliasTable);
        setI32LE(plan, planRow + 20, byteLength(aliases) / 8);
    }
    const digest = newBuffer();
    if (!appendSha256Hex(&manifest, &mut digest)) { return -1; }
    const text = newBuffer();
    quoted(1, &name, 0, byteLength(name), &mut text);
    quoted(2, &digest, 0, byteLength(digest), &mut text);
    if (byteLength(version) > 0) { quoted(3, &version, 0, byteLength(version), &mut text); }
    if (isRegistry == 1) {
        truncateBytes(digest, 0);
        const releasePaths = newBuffer();
        const releaseFiles = newBuffer();
        if (!registrySnapshot(&root, &mut releasePaths, &mut releaseFiles, &mut digest) ||
            (planning && !planRelease(&mut plan, planRow, &root, &releasePaths, &releaseFiles))) { return -1; }
        quoted(4, &digest, 0, byteLength(digest), &mut text);
    }
    addLiteral(5, &mut text);
    const order = newBuffer();
    orderAliases(&values, &aliases, &mut order);
    let cursor = 0;
    while (cursor < byteLength(order)) {
        const alias = readWord(&order, cursor);
        const loc = alias / 8 * 12;
        const kind = readWord(&locations, loc);
        if (isRegistry == 1 && kind != 8) { return -1; }
        const rule = newBuffer();
        const begin = readWord(&requirements, alias);
        appendRange(&values, begin, begin + readWord(&requirements, alias + 4), &mut rule);
        const target = newBuffer();
        const selected = newBuffer();
        let pinned = -1;
        if (locked) {
            const name = newBuffer();
            const start = readWord(&aliases, alias);
            appendRange(&values, start, start + readWord(&aliases, alias + 4), &mut name);
            pinned = lockedTarget(&lock, &pins, row / 24, &name);
            if (pinned < 0) { return -1; }
            if (kind != 6) {
                const version = 4 + pinned * 8;
                const start = readWord(&pins, version);
                const length = readWord(&pins, version + 4);
                if (length == 0 || !appendRange(&lock, start, start + length, &mut selected)) { return -1; }
            }
        }
        if (!childPath(&root, &registry, &values, loc, &locations, &rule, &mut target, &mut selected)) {
            return -1;
        }
        const registryTarget = newBuffer();
        if (kind == 8) {
            const start = readWord(&locations, loc + 4);
            appendRange(&values, start, start + readWord(&locations, loc + 8), &mut registryTarget);
        }
        const id = visit(&target, &registry, &selected, &rule, &registryTarget, &mut paths, &mut rows, &mut records, depth + 1, &lock, &pins, &mut plan);
        if (id < 0 || (locked && id != pinned)) { return -1; }
        const start = readWord(&aliases, alias);
        if (planning) {
            const field = aliasTable + cursor / 4 * 12;
            if (!planString(&mut plan, field, &values, start, start + readWord(&aliases, alias + 4))) { return -1; }
            setI32LE(plan, field + 8, id);
        }
        appendRange(&values, start, start + readWord(&aliases, alias + 4), &mut text);
        addLiteral(6, &mut text);
        appendI32(id, &mut text);
        pushByte(text, 10);
        cursor = cursor + 4;
    }
    setI32LE(rows, row + 8, byteLength(records));
    setI32LE(rows, row + 12, byteLength(text));
    if (!appendBytes(&text, &mut records)) { return -1; }
    setI32LE(rows, row + 20, 1);
    return row / 24;
}

function resolve(root: &ByteBuffer, registry: &ByteBuffer, output: &mut ByteBuffer,
                 lock: &ByteBuffer, pins: &ByteBuffer, plan: &mut ByteBuffer): bool {
    const namespace = newBuffer();
    if (byteLength(registry) > 0 && tryCanonicalPath(registry, namespace) != 0) { return false; }
    const paths = newBuffer();
    const rows = newBuffer();
    const records = newBuffer();
    const empty = newBuffer();
    if (visit(&root, &namespace, &empty, &empty, &empty, &mut paths, &mut rows, &mut records, 0, &lock, &pins, &mut plan) != 0 ||
        byteLength(records) > 1048576 - 12) { return false; }
    if (byteLength(plan) > 0 && byteLength(lock) == 0) { setI32LE(plan, 8, byteLength(rows) / 24); }
    addLiteral(7, &mut output);
    let row = 0;
    while (row < byteLength(rows)) {
        const start = readWord(&rows, row + 8);
        if (!appendRange(&records, start, start + readWord(&rows, row + 12), &mut output)) { return false; }
        row = row + 24;
    }
    return true;
}

export function generateLock(root: &ByteBuffer, registry: &ByteBuffer, output: &mut ByteBuffer): bool {
    const empty = newBuffer();
    const unused = newBuffer();
    return resolve(&root, &registry, &mut output, &empty, &empty, &mut unused);
}

export function generatePackagePlan(root: &ByteBuffer, registry: &ByteBuffer, plan: &mut ByteBuffer): bool {
    const path = newBuffer();
    if (!appendBytes(&root, &mut path) || byteLength(path) > 4096) { return false; }
    slash(&mut path);
    const rootLength = byteLength(path);
    addLiteral(0, &mut path);
    const manifest = newBuffer();
    if (tryReadFile(path, 1048576, manifest) != 0) { return false; }
    truncateBytes(path, rootLength);
    const lockName = [100, 111, 111, 109, 46, 108, 111, 99, 107];
    let i = 0;
    while (i < lockName.length) { pushByte(path, lockName[i]); i = i + 1; }
    const lock = newBuffer();
    if (tryReadFile(path, 1048576, lock) != 0) { return false; }
    const names = newBuffer();
    const identity = newBuffer();
    const requirements = newBuffer();
    const locations = newBuffer();
    const values = newBuffer();
    const hashes = newBuffer();
    const pins = newBuffer();
    repeatByte(0, 24, &mut identity);
    initLockPins(&mut pins);
    if (!validateManifest(&manifest, &mut names, &mut identity, &mut requirements, &mut locations, &mut values).valid ||
        !appendSha256Hex(&manifest, &mut hashes) ||
        !validateLock(&lock, &values, &names, &identity, &requirements, &hashes, &mut pins).valid) { return false; }
    const count = readWord(&pins, 0);
    if (!startPlan(count, &mut plan)) { return false; }
    const regenerated = newBuffer();
    if (!resolve(&root, &registry, &mut regenerated, &lock, &pins, &mut plan) ||
        !bytesEqual(&regenerated, &lock)) { return false; }
    return validEntries(&plan);
}

function startPlan(count: i32, plan: &mut ByteBuffer): bool {
    pushByte(plan, 68);
    pushByte(plan, 80);
    pushByte(plan, 77);
    pushByte(plan, 0);
    pushI32LE(plan, 1);
    pushI32LE(plan, count);
    return repeatByte(0, count * 32, &mut plan);
}

export function generateFreshPlan(root: &ByteBuffer, registry: &ByteBuffer, plan: &mut ByteBuffer): bool {
    const unused = newBuffer();
    const empty = newBuffer();
    return startPlan(128, &mut plan) &&
        resolve(&root, &registry, &mut unused, &empty, &empty, &mut plan) && validEntries(&plan);
}

function validEntries(plan: &ByteBuffer): bool {
    if (!validPackagePlan(&plan)) { return false; }
    const count = readWord(&plan, 8);
    const entry = newBuffer();
    let id = 0;
    while (id < count) {
        truncateBytes(entry, 0);
        if (!appendPackageEntry(&plan, id, &mut entry) || !packageAllows(&plan, &entry, id)) { return false; }
        id = id + 1;
    }
    return true;
}
