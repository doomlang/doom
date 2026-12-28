import { renderPackageGraph } from "../package/graph.dm";
import { stageRelease } from "../package/publication.dm";
import { writeFileAtomic } from "std/files";
import { appendBytes } from "std/buffer";
import { generateLock, generatePackagePlan, generateFreshPlan } from "../package/lock_writer.dm";
import { verifyRegistry } from "../package/registry.dm";
import { discoverVersion } from "../package/discovery.dm";
import { appendSha256Hex } from "std/checksum";
import { compareVersions, matchesRequirement, validRequirement, validVersion } from "std/semver";
import { validateManifest, validateLock, initLockPins, Validation } from "../package/metadata.dm";
import { appendI32 } from "std/num";
import { argBytes, newBuffer, byteAt, byteLength, pushI32LE, pushByte } from "std/bytes";
import { printBytes, println } from "std/io";
import { tryReadFile, tryWriteFile } from "std/fs";
import { StdLocation } from "../frontend/modules.dm";
import { appendPackageEntry } from "../frontend/package_plan.dm";
import { compileSource } from "./compile.dm";
import { named, stdOption, helpFlag } from "./arguments.dm";

function metadataError(path: &ByteBuffer, error: Validation): i32 {
    const offset = newBuffer();
    pushByte(offset, 58);
    appendI32(error.offset, &mut offset);
    printBytes(path);
    printBytes(offset);
    println(": error: invalid package metadata or unsupported syntax");
    return 3;
}

export function validatePackage(count: i32): i32 {
    const manifestPath = argBytes(1);
    const lockPath = argBytes(2);
    const manifest = newBuffer();
    const lock = newBuffer();
    if (tryReadFile(manifestPath, 1048576, manifest) != 0 || tryReadFile(lockPath, 1048576, lock) != 0) {
        println("doomc: could not read package metadata");
        return 3;
    }
    const declared = newBuffer();
    const identity = newBuffer();
    const requirements = newBuffer();
    const locations = newBuffer();
    const values = newBuffer();
    pushI32LE(identity, 0);
    pushI32LE(identity, 0);
    pushI32LE(identity, 0);
    pushI32LE(identity, 0);
    pushI32LE(identity, 0);
    pushI32LE(identity, 0);
    const checked = validateManifest(&manifest, &mut declared, &mut identity, &mut requirements, &mut locations, &mut values);
    if (!checked.valid) { return metadataError(&manifestPath, checked); }
    const hashes = newBuffer();
    if (!appendSha256Hex(&manifest, &mut hashes)) { return 3; }
    let index = 3;
    while (index < count) {
        const path = argBytes(index);
        const input = newBuffer();
        if (tryReadFile(path, 1048576, input) != 0 || !appendSha256Hex(&input, &mut hashes)) {
            printBytes(path);
            println(": error: could not read or hash dependency manifest");
            return 3;
        }
        index = index + 1;
    }
    const pins = newBuffer();
    initLockPins(&mut pins);
    const locked = validateLock(&lock, &values, &declared, &identity, &requirements, &hashes, &mut pins);
    if (!locked.valid) { return metadataError(&lockPath, locked); }
    return 0;
}

export function selectVersion(count: i32): i32 {
    const requirement = argBytes(1);
    const length = byteLength(requirement);
    if (!validRequirement(&requirement, 0, length)) {
        println("doomc: invalid version requirement");
        return 3;
    }
    let best = -1;
    let index = 2;
    while (index < count) {
        const candidate = argBytes(index);
        if (!validVersion(&candidate, 0, byteLength(candidate))) {
            println("doomc: invalid candidate version");
            return 3;
        }
        if (matchesRequirement(&requirement, 0, length, &candidate, 0, byteLength(candidate))) {
            if (best < 0) { best = index; }
            else {
                const prior = argBytes(best);
                if (compareVersions(&candidate, &prior) > 0) { best = index; }
            }
        }
        index = index + 1;
    }
    if (best < 0) {
        println("doomc: no version matches the requirement");
        return 3;
    }
    const selected = argBytes(best);
    printBytes(selected);
    println("");
    return 0;
}

export function discover(): i32 {
    const requirement = argBytes(1);
    const directory = argBytes(2);
    const selected = newBuffer();
    const status = discoverVersion(&directory, &requirement, &mut selected);
    if (status != 0) {
        if (status == 1) { println("doomc: no version matches the requirement"); }
        else { println("doomc: invalid requirement or unreadable version directory"); }
        return 3;
    }
    printBytes(selected);
    println("");
    return 0;
}

export function verifyRelease(): i32 {
    const directory = argBytes(1);
    const expected = argBytes(2);
    if (!verifyRegistry(&directory, &expected)) {
        println("doomc: registry release checksum mismatch or unreadable release");
        return 3;
    }
    return 0;
}

export function writePackageMetadata(count: i32, plan: bool): i32 {
    const root = argBytes(1);
    const path = argBytes(2);
    const registry = newBuffer();
    if (count == 4) {
        const target = argBytes(3);
        appendBytes(&target, &mut registry);
    }
    const output = newBuffer();
    let generated = false;
    if (plan) { generated = generatePackagePlan(&root, &registry, &mut output); }
    else { generated = generateLock(&root, &registry, &mut output); }
    if (!generated) {
        println("doomc: could not resolve package graph or verify locked package metadata");
        return 3;
    }
    if (tryWriteFile(path, output) != 0) {
        println("doomc: could not create package metadata output");
        return 3;
    }
    return 0;
}

struct PackageOptions {
    valid: bool;
    directory: i32;
    output: i32;
    registry: i32;
    standard: i32;
    mode: i32;
    replace: bool;
}

function packageOptions(count: i32, action: i32): PackageOptions {
    let directory = -1;
    let output = -1;
    let registry = -1;
    let standard = -1;
    let mode = 0;
    let kind = false;
    let replace = false;
    let cursor = 2;
    let valid = true;
    if (cursor < count) {
        const first = argBytes(cursor);
        if (byteLength(first) > 0 && byteAt(first, 0) != 45) {
            directory = cursor;
            cursor = cursor + 1;
        }
    }
    while (cursor < count) {
        if (named(cursor, 9, 25534604355776739, 101)) {
            if (action != 1 || replace) { valid = false; break; }
            replace = true;
            cursor = cursor + 1;
            continue;
        }
        if (cursor + 1 == count) { valid = false; break; }
        if (named(cursor, 2, 5871, 0) && output < 0 && (action == 1 || action == 2 || action == 5)) { output = cursor + 1; }
        else if (named(cursor, 10, 25534604336855540, 14713) && registry < 0) { registry = cursor + 1; }
        else if (named(cursor, 9, 25534642715849321, 114) && standard < 0 && (action == 4 || action == 5)) { standard = cursor + 1; }
        else if (named(cursor, 6, 1558493951844, 0) && !kind && action == 5) {
            kind = true;
            if (named(cursor + 1, 7, 478626548774130, 0)) { mode = 1; }
            else if (named(cursor + 1, 8, 55933938895204837, 0)) { mode = 2; }
            else if (!named(cursor + 1, 8, 55705272114213477, 0)) { valid = false; break; }
        } else { valid = false; break; }
        cursor = cursor + 2;
    }
    if ((action == 2 || action == 5) && output < 0) { valid = false; }
    return PackageOptions {
        valid: valid, directory: directory, output: output, registry: registry,
        standard: standard, mode: mode, replace: replace,
    };
}

function packageUsage(): void {
    println("  doomc pkg lock [DIRECTORY] [-o LOCKFILE] [--replace] [--registry DIR]");
    println("  doomc pkg plan [DIRECTORY] -o FILE.dpm [--registry DIR]");
    println("  doomc pkg verify [DIRECTORY] [--registry DIR]");
    println("  doomc pkg graph [DIRECTORY] [--registry DIR]");
    println("  doomc pkg check [DIRECTORY] [--registry DIR] [--std-dir DIR]");
    println("  doomc pkg emit [DIRECTORY] -o OUTPUT [--kind bytecode|link-ir|c-source] [--registry DIR] [--std-dir DIR]");
}

function defaultLockPath(directory: &ByteBuffer, path: &mut ByteBuffer): bool {
    if (byteLength(directory) == 0 || byteLength(directory) > 4086 || !appendBytes(&directory, &mut path)) {
        return false;
    }
    if (byteAt(directory, byteLength(directory) - 1) != 47) { pushByte(path, 47); }
    const filename = [100, 111, 111, 109, 46, 108, 111, 99, 107];
    let i = 0;
    while (i < filename.length) { pushByte(path, filename[i]); i = i + 1; }
    return true;
}

function stagePackage(count: i32): i32 {
    if (count < 5) { return 1; }
    const standard = stdOption(5, count);
    if (standard.argument < -1) { return 1; }
    const source = argBytes(2);
    const stage = argBytes(3);
    const registry = argBytes(4);
    if (!stageRelease(&source, &stage)) {
        println("doomc: could not stage a versioned registry package");
        return 3;
    }
    const plan = newBuffer();
    const entry = newBuffer();
    if (!generateFreshPlan(&stage, &registry, &mut plan) || !appendPackageEntry(&plan, 0, &mut entry)) {
        println("doomc: could not resolve the staged registry package");
        return 3;
    }
    return compileSource(&entry, &plan, -1, standard, 1);
}

export function packageCommand(count: i32): i32 {
    if (count == 1 || (count == 2 && helpFlag(1))) {
        packageUsage();
        return 0;
    }
    if (named(1, 13, 65252778794776933, 29204445669)) { return stagePackage(count); }
    let action = 0;
    if (named(1, 4, 228323819, 0)) { action = 1; } // lock
    if (named(1, 4, 236663022, 0)) { action = 2; } // plan
    if (named(1, 6, 4081801917305, 0)) { action = 3; } // verify
    if (named(1, 5, 26794881515, 0)) { action = 4; } // check
    if (named(1, 4, 213611764, 0)) { action = 5; } // emit
    if (named(1, 5, 27889530984, 0)) { action = 6; } // graph
    if (action == 0) { packageUsage(); return 1; }
    if (count == 3 && helpFlag(2)) { packageUsage(); return 0; }
    const options = packageOptions(count, action);
    if (!options.valid) {
        println("doomc: invalid package arguments");
        packageUsage();
        return 1;
    }

    const directory = newBuffer();
    if (options.directory < 0) { pushByte(directory, 46); }
    else {
        const argument = argBytes(options.directory);
        appendBytes(&argument, &mut directory);
    }
    const registry = newBuffer();
    if (options.registry >= 0) {
        const argument = argBytes(options.registry);
        if (byteLength(argument) == 0) { return 1; }
        appendBytes(&argument, &mut registry);
    }
    const artifact = newBuffer();
    let generated = false;
    if (action == 1) { generated = generateLock(&directory, &registry, &mut artifact); }
    else { generated = generatePackagePlan(&directory, &registry, &mut artifact); }
    if (!generated) {
        println("doomc: could not resolve package graph or verify locked package metadata");
        return 3;
    }
    if (action == 3) { return 0; }
    if (action == 6) {
        const json = newBuffer();
        if (!renderPackageGraph(&artifact, &mut json)) {
            println("doomc: could not encode package graph as JSON");
            return 3;
        }
        printBytes(json);
        return 0;
    }
    if (action == 4 || action == 5) {
        const entry = newBuffer();
        if (!appendPackageEntry(&artifact, 0, &mut entry)) { return 3; }
        const standard = StdLocation { argument: options.standard, directory: true };
        let mode = options.mode;
        if (action == 4) { mode = 1; }
        return compileSource(&entry, &artifact, options.output, standard, mode);
    }
    const output = newBuffer();
    if (options.output < 0) {
        if (!defaultLockPath(&directory, &mut output)) { return 3; }
    } else {
        const argument = argBytes(options.output);
        appendBytes(&argument, &mut output);
    }
    let published = 0;
    if (options.replace) { published = writeFileAtomic(&output, &artifact); }
    else { published = tryWriteFile(output, artifact); }
    if (published != 0) {
        printBytes(output);
        println(": error: could not create package metadata output");
        return 3;
    }
    return 0;
}
