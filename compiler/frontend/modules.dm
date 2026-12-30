import { argBytes, byteAt, byteLength, newBuffer, pushByte, pushI32LE, setI32LE } from "std/bytes";
import { printBytes, println } from "std/io";
import { appendI32 } from "std/num";
import { directoryPrefixLength } from "std/path";
import { linePosition } from "std/text";
import { firstInvalidOffset } from "std/utf8";
import { tryCanonicalPath } from "std/fs";
import { readNode, readWord, syntaxArenaLimit } from "./arena.dm";
import { parseValidatedModule } from "./parser.dm";
import { readSource } from "./source.dm";
import { packageSpecifier, packageTarget, appendPackageEntry, packageAllows } from "./package_plan.dm";
import { standardModule } from "../semantic/intrinsics.dm";

export struct Module {
    path: i32;
    length: i32;
    root: i32;
    source: i32;
}

export function moduleCount(modules: &ByteBuffer): i32 {
    return byteLength(modules) / 16;
}

export function moduleAt(modules: &ByteBuffer, index: i32): Module {
    const offset = index * 16;
    return Module { path: readWord(&modules, offset), length: readWord(&modules, offset + 4),
        root: readWord(&modules, offset + 8) - 1, source: readWord(&modules, offset + 12) };
}

function appendRange(source: &ByteBuffer, begin: i32, end: i32, target: &mut ByteBuffer): void {
    let index = begin;
    while (index < end) {
        pushByte(target, byteAt(source, index));
        index = index + 1;
    }
}

function diagnosticLocation(path: &ByteBuffer, source: &ByteBuffer, start: i32, offset: i32): void {
    printBytes(path);
    const position = linePosition(&source, start, offset);
    if (!position.valid) { return; }
    const suffix = newBuffer();
    pushByte(suffix, 58);
    appendI32(position.line, &mut suffix);
    pushByte(suffix, 58);
    appendI32(position.column, &mut suffix);
    printBytes(suffix);
}

export function printModuleLocation(paths: &ByteBuffer, modules: &ByteBuffer, source: &ByteBuffer, id: i32, offset: i32): void {
    const module = moduleAt(&modules, id);
    const path = newBuffer();
    appendRange(&paths, module.path, module.path + module.length, &mut path);
    diagnosticLocation(&path, &source, module.source, offset);
}

function samePath(paths: &ByteBuffer, module: Module, path: &ByteBuffer): bool {
    if (module.length != byteLength(path)) { return false; }
    let i = 0;
    while (i < module.length) {
        if (byteAt(paths, module.path + i) != byteAt(path, i)) { return false; }
        i = i + 1;
    }
    return true;
}

function relativePath(parent: &ByteBuffer, source: &ByteBuffer, start: i32,
                      end: i32, output: &mut ByteBuffer): bool {
    const size = end - start;
    if (size < 3 || byteAt(source, start) != 46) { return false; }
    if (byteAt(source, start + 1) != 47
        && !(size >= 4 && byteAt(source, start + 1) == 46 && byteAt(source, start + 2) == 47)) {
        return false;
    }
    if (byteAt(source, end - 1) == 47) { return false; }
    const directory = directoryPrefixLength(&parent);
    let dot = end - 1;
    while (dot >= start && byteAt(source, dot) != 47 && byteAt(source, dot) != 46) { dot = dot - 1; }
    const explicit = dot >= start && byteAt(source, dot) == 46;
    let suffix = 3;
    if (explicit) {
        if (end - dot != 3 || byteAt(source, dot + 1) != 100 || byteAt(source, dot + 2) != 109) { return false; }
        suffix = 0;
    }
    if (directory + size + suffix > 4096) { return false; }
    appendRange(&parent, 0, directory, &mut output);
    appendRange(&source, start, end, &mut output);
    if (!explicit) {
        pushByte(output, 46);
        pushByte(output, 100);
        pushByte(output, 109);
    }
    return true;
}

export struct StdLocation {
    argument: i32;
    directory: bool;
}

function standardPath(location: &ByteBuffer, directory: bool, source: &ByteBuffer,
                      start: i32, end: i32, path: &mut ByteBuffer): bool {
    let length = byteLength(location);
    let separator = 0;
    if (directory) {
        if (byteAt(location, length - 1) != 47) { separator = 1; }
    } else {
        length = directoryPrefixLength(&location);
    }
    if (length + separator + end - start - 4 + 3 > 4096) { return false; }
    appendRange(&location, 0, length, &mut path);
    if (separator == 1) { pushByte(path, 47); }
    appendRange(&source, start + 4, end, &mut path);
    pushByte(path, 46); // .dm
    pushByte(path, 100);
    pushByte(path, 109);
    return true;
}

function visit(path: &ByteBuffer, paths: &mut ByteBuffer, sources: &mut ByteBuffer, arena: &mut ByteBuffer,
               modules: &mut ByteBuffer, edges: &mut ByteBuffer, standardLibrary: StdLocation,
               plan: &ByteBuffer, owner: i32, depth: i32): i32 {
    const canonical = newBuffer();
    if (tryCanonicalPath(path, canonical) != 0) {
        printBytes(path);
        println(": error: could not resolve source path");
        return -5;
    }
    if (!packageAllows(&plan, &canonical, owner)) {
        printBytes(canonical);
        println(": error: source is outside the importing package or its release file set");
        return -5;
    }
    let id = 0;
    const existing = moduleCount(&modules);
    while (id < existing) {
        const module = moduleAt(&modules, id);
        if (samePath(&paths, module, &canonical)) {
            if (module.root < 0) {
                printBytes(canonical);
                println(": error: cyclic module import");
                return -5;
            }
            return id;
        }
        id = id + 1;
    }
    if (depth >= 48 || existing >= 256) {
        printBytes(canonical);
        println(": error: project exceeds 48 levels of imports or 256 modules");
        return -5;
    }

    const input = newBuffer();
    const read = readSource(&canonical, &mut input);
    if (read == 5) { return -4; }
    if (read != 0) {
        printBytes(canonical);
        println(": error: could not read source");
        return -5;
    }
    const sourceStart = byteLength(sources);
    // Reserve the module separator as well as its source bytes.
    if (sourceStart + byteLength(input) >= 1048576) { return -4; }
    const invalid = firstInvalidOffset(&input);
    if (invalid >= 0) {
        diagnosticLocation(&canonical, &input, 0, invalid);
        println(": error: invalid UTF-8 source");
        return -2;
    }
    const nodeStart = byteLength(arena) / 16;
    const parsed = parseValidatedModule(&input, &mut arena);
    if (syntaxArenaLimit(parsed)) {
        printBytes(canonical);
        println(": error: project syntax tree exceeds the 1 MiB bootstrap arena");
        return -5;
    }
    if (parsed < 0) {
        diagnosticLocation(&canonical, &input, 0, -parsed - 1);
        println(": error: invalid syntax");
        return -2;
    }
    const nodeEnd = byteLength(arena) / 16;
    pushI32LE(modules, byteLength(paths));
    pushI32LE(modules, byteLength(canonical));
    pushI32LE(modules, 0);
    pushI32LE(modules, sourceStart);
    appendRange(&canonical, 0, byteLength(canonical), &mut paths);
    appendRange(&input, 0, byteLength(input), &mut sources);
    pushByte(sources, 10); // Separate trailing tokens of adjacent modules.

    // Rebase the newly appended spans into the combined project source.
    let index = nodeStart;
    while (sourceStart != 0 && index < nodeEnd) {
        const node = readNode(&arena, index);
        setI32LE(arena, index * 16 + 4, node.start + sourceStart);
        setI32LE(arena, index * 16 + 8, node.end + sourceStart);
        index = index + 1;
    }

    // Keep only import roots for the forward pass. Later visits append to
    // the same arena, so the recorded indices remain valid across recursion.
    const imports = newBuffer();
    let remaining = readNode(&arena, nodeEnd - 1).children;
    index = nodeEnd - 2;
    while (remaining > 0) {
        const declaration = readNode(&arena, index);
        if (declaration.kind == 211) { pushI32LE(imports, index); }
        let pending = declaration.children;
        index = index - 1;
        while (pending > 0) {
            pending = pending - 1 + readNode(&arena, index).children;
            index = index - 1;
        }
        remaining = remaining - 1;
    }
    remaining = byteLength(imports) / 4;
    while (remaining > 0) {
        remaining = remaining - 1;
        index = readWord(&imports, remaining * 4);
        const literal = readNode(&arena, index - 1);
        const pathStart = literal.start - sourceStart + 1;
        const pathEnd = literal.end - sourceStart - 1;
        const standard = standardModule(&input, pathStart, pathEnd);
        let target = -5;
        if (standard == 3 || standard >= 6) {
            if (standardLibrary.argument < 0) {
                diagnosticLocation(&canonical, &input, 0, pathStart);
                println(": error: source standard module requires --std-dir DIR");
                return -5;
            }
            const location = argBytes(standardLibrary.argument);
            if (byteLength(location) == 0 || byteLength(location) > 4096) {
                diagnosticLocation(&canonical, &input, 0, pathStart);
                println(": error: invalid standard library location");
                return -5;
            }
            if (standard == 3 && !standardLibrary.directory) {
                target = visit(&location, &mut paths, &mut sources, &mut arena, &mut modules, &mut edges, standardLibrary, &plan, -1, depth + 1);
            } else {
                const childPath = newBuffer();
                if (!standardPath(&location, standardLibrary.directory, &input, pathStart, pathEnd, &mut childPath)) {
                    diagnosticLocation(&canonical, &input, 0, pathStart);
                    println(": error: standard library module path exceeds 4096 bytes");
                    return -5;
                }
                target = visit(&childPath, &mut paths, &mut sources, &mut arena, &mut modules, &mut edges, standardLibrary, &plan, -1, depth + 1);
            }
        } else if (standard > 0) {
            target = 256 + standard;
        } else if (packageSpecifier(&input, pathStart, pathEnd)) {
            const package = packageTarget(&plan, owner, &input, pathStart + 4, pathEnd);
            if (package < 0) {
                diagnosticLocation(&canonical, &input, 0, pathStart);
                println(": error: package dependency is not declared in this scope or no package plan was supplied");
                return -5;
            }
            const childPath = newBuffer();
            if (!appendPackageEntry(&plan, package, &mut childPath)) {
                diagnosticLocation(&canonical, &input, 0, pathStart);
                println(": error: could not read package entry path from the plan");
                return -5;
            }
            target = visit(&childPath, &mut paths, &mut sources, &mut arena, &mut modules, &mut edges,
                standardLibrary, &plan, package, depth + 1);
        } else {
            const childPath = newBuffer();
            if (owner < 0 && byteLength(plan) > 0) {
                diagnosticLocation(&canonical, &input, 0, pathStart);
                println(": error: standard modules in a package build must import via std/");
                return -5;
            }
            if (!relativePath(&canonical, &input, pathStart, pathEnd, &mut childPath)) {
                diagnosticLocation(&canonical, &input, 0, pathStart);
                println(": error: expected a relative .dm import path no longer than 4096 bytes");
                return -5;
            }
            target = visit(&childPath, &mut paths, &mut sources, &mut arena, &mut modules, &mut edges,
                standardLibrary, &plan, owner, depth + 1);
        }
        if (target < 0) { return target; }
        pushI32LE(edges, id);
        pushI32LE(edges, target);
        pushI32LE(edges, index);
    }
    setI32LE(modules, id * 16 + 8, nodeEnd);
    return id;
}

export function loadProject(input: &ByteBuffer, sources: &mut ByteBuffer, arena: &mut ByteBuffer,
                            modules: &mut ByteBuffer, edges: &mut ByteBuffer, paths: &mut ByteBuffer,
                            standardLibrary: StdLocation, plan: &ByteBuffer): i32 {
    let owner = -1;
    if (byteLength(plan) > 0) { owner = 0; }
    return visit(&input, &mut paths, &mut sources, &mut arena, &mut modules, &mut edges,
        standardLibrary, &plan, owner, 0);
}
