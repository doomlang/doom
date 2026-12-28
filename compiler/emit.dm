import { renderPackageGraph } from "./package/graph.dm";
import { stageRelease } from "./package/publication.dm";
import { writeFileAtomic } from "std/files";
import { appendBytes } from "std/buffer";
import { generateLock, generatePackagePlan, generateFreshPlan } from "./package/lock_writer.dm";
import { verifyRegistry } from "./package/registry.dm";
import { discoverVersion } from "./package/discovery.dm";
import { appendSha256Hex } from "std/checksum";
import { compareVersions, matchesRequirement, validRequirement, validVersion } from "std/semver";
import { validateManifest, validateLock, initLockPins, Validation } from "./package/metadata.dm";
import { appendI32 } from "std/num";
import { argBytes, argCount, newBuffer, byteAt, byteLength, pushI32LE, pushByte } from "std/bytes";
import { printBytes, println } from "std/io";
import { tryReadFile, tryWriteFile } from "std/fs";
import { StdLocation, loadProject, moduleCount, printModuleLocation } from "./frontend/modules.dm";
import { validPackagePlan, appendPackageEntry } from "./frontend/package_plan.dm";
import { analyzeConstant } from "./semantic/constant.dm";
import { encodeLocals } from "./backend/locals.dm";
import { encodeConstant } from "./backend/constant_bytecode.dm";

function compileSource(input: &ByteBuffer, plan: &ByteBuffer, outputIndex: i32,
                       standardLibrary: StdLocation, native: bool): i32 {
    const source = newBuffer();
    const arena = newBuffer();
    const modules = newBuffer();
    const edges = newBuffer();
    const paths = newBuffer();
    const loaded = loadProject(&input, &mut source, &mut arena, &mut modules, &mut edges, &mut paths, standardLibrary, &plan);
    if (loaded == -4) {
        println("doomc: project source exceeds the 1 MiB bootstrap buffer");
        return 3;
    }
    if (loaded == -2) { return 2; }
    if (loaded == -5) { return 3; }
    if (loaded < 0) {
        println("doomc: could not resolve imports; pass --std-dir DIR for standard modules");
        return 3;
    }
    const artifact = newBuffer();
    let constant = false;
    if (!native && moduleCount(&modules) == 1) {
        const program = analyzeConstant(&source, &arena);
        if (program.valid) {
            encodeConstant(program, &mut artifact);
            constant = true;
        }
    }
    if (!constant) {
        const encoding = encodeLocals(&source, &arena, &modules, &edges, &mut artifact, native);
        if (!encoding.valid) {
            if (encoding.module >= 0) {
                printModuleLocation(&paths, &modules, encoding.module, encoding.offset);
                if (encoding.requiresNative) { println(": error: C import requires emit --kind link-ir"); }
                else { println(": error: type checking or bytecode lowering failed in this function"); }
            } else {
                println("doomc: type checking or bytecode lowering failed during declaration or import resolution");
            }
            return 3;
        }
    }
    if (outputIndex < 0) { return 0; }
    const output = argBytes(outputIndex);
    const written = tryWriteFile(output, artifact);
    if (written != 0) {
        printBytes(output);
        if (written == 2) { println(": error: output file already exists"); }
        else { println(": error: could not write bytecode"); }
        return 3;
    }
    return 0;
}

function compile(inputIndex: i32, outputIndex: i32, standardLibrary: StdLocation, native: bool, packagePlan: bool): i32 {
    const path = argBytes(inputIndex);
    const plan = newBuffer();
    if (!packagePlan) { return compileSource(&path, &plan, outputIndex, standardLibrary, native); }
    if (tryReadFile(path, 1048576, plan) != 0 || !validPackagePlan(&plan)) {
        printBytes(path);
        println(": error: invalid or unreadable package plan");
        return 3;
    }
    const entry = newBuffer();
    if (!appendPackageEntry(&plan, 0, &mut entry)) { return 3; }
    return compileSource(&entry, &plan, outputIndex, standardLibrary, native);
}

function packed(arg: &ByteBuffer, start: i32, end: i32): i64 {
    let value: i64 = 0;
    let offset = start;
    while (offset < end) {
        const byte = byteAt(arg, offset);
        if (byte > 127) { return -1; }
        value = value * 128 + (byte as i64);
        offset = offset + 1;
    }
    return value;
}

function named(index: i32, length: i32, prefix: i64, suffix: i64): bool {
    const arg = argBytes(index);
    if (byteLength(arg) != length) { return false; }
    let split = length;
    if (split > 8) { split = 8; }
    return packed(&arg, 0, split) == prefix && packed(&arg, split, length) == suffix;
}

function metadataError(path: &ByteBuffer, error: Validation): i32 {
    const offset = newBuffer();
    pushByte(offset, 58);
    appendI32(error.offset, &mut offset);
    printBytes(path);
    printBytes(offset);
    println(": error: invalid package metadata or unsupported syntax");
    return 3;
}

function validatePackage(count: i32): i32 {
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

function selectVersion(count: i32): i32 {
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

function discover(): i32 {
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

function verifyRelease(): i32 {
    const directory = argBytes(1);
    const expected = argBytes(2);
    if (!verifyRegistry(&directory, &expected)) {
        println("doomc: registry release checksum mismatch or unreadable release");
        return 3;
    }
    return 0;
}

function writePackageMetadata(count: i32, plan: bool): i32 {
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
    native: bool;
    replace: bool;
}

function packageOptions(count: i32, action: i32): PackageOptions {
    let directory = -1;
    let output = -1;
    let registry = -1;
    let standard = -1;
    let native = false;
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
            native = named(cursor + 1, 7, 478626548774130, 0);
            if (!native && !named(cursor + 1, 8, 55705272114213477, 0)) { valid = false; break; }
        } else { valid = false; break; }
        cursor = cursor + 2;
    }
    if ((action == 2 || action == 5) && output < 0) { valid = false; }
    return PackageOptions {
        valid: valid, directory: directory, output: output, registry: registry,
        standard: standard, native: native, replace: replace,
    };
}

function packageUsage(): void {
    println("  doomc pkg lock [DIRECTORY] [-o LOCKFILE] [--replace] [--registry DIR]");
    println("  doomc pkg plan [DIRECTORY] -o FILE.dpm [--registry DIR]");
    println("  doomc pkg verify [DIRECTORY] [--registry DIR]");
    println("  doomc pkg graph [DIRECTORY] [--registry DIR]");
    println("  doomc pkg check [DIRECTORY] [--registry DIR] [--std-dir DIR]");
    println("  doomc pkg emit [DIRECTORY] -o OUTPUT [--kind bytecode|link-ir] [--registry DIR] [--std-dir DIR]");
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
    return compileSource(&entry, &plan, -1, standard, true);
}

function packageCommand(count: i32): i32 {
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
        return compileSource(&entry, &artifact, options.output, standard, options.native || action == 4);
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

function usage(): void {
    println("DOOM self-hosted compiler");
    println("  doomc check (INPUT | --package-plan FILE.dpm) [--std-dir DIR]");
    println("  doomc emit [--kind bytecode|link-ir] (INPUT | --package-plan FILE.dpm) -o OUTPUT [--std-dir DIR]");
    println("  doomc validate-package MANIFEST LOCKFILE [DEPENDENCY_MANIFEST...]");
    println("  doomc select-version REQUIREMENT CANDIDATE...");
    println("  doomc discover-version REQUIREMENT DIRECTORY");
    println("  doomc verify-registry DIRECTORY SHA256");
    println("  doomc pkg [lock|plan|verify|graph|check|emit]");
    println("  doomc lock-package DIRECTORY OUTPUT [REGISTRY]");
    println("  doomc plan-package DIRECTORY OUTPUT [REGISTRY]");
    println("  doomc --help");
    println("  doomc --version");
}

function badArguments(): i32 {
    println("doomc: invalid arguments");
    usage();
    return 1;
}

function stdOption(next: i32, count: i32): StdLocation {
    if (count == next) { return StdLocation { argument: -1, directory: false }; }
    if (count == next + 2) {
        if (named(next, 9, 25534642715849321, 114)) { // --std-dir
            return StdLocation { argument: next + 1, directory: true };
        }
        if (named(next, 11, 25534642715848947, 1635561)) { // --std-ascii
            return StdLocation { argument: next + 1, directory: false };
        }
    }
    return StdLocation { argument: -2, directory: false };
}

function packageFlag(index: i32): bool {
    return named(index, 14, 25534534535278823, 3482649833710); // --package-plan
}

function helpFlag(index: i32): bool {
    return named(index, 6, 1558487594608, 0) || named(index, 2, 5864, 0); // --help or -h
}

function main(): i32 {
    const count = argCount();
    if (count == 0 || (count == 1 && (helpFlag(0) || named(0, 4, 219772528, 0)))) {
        usage();
        return 0;
    }
    const checking = named(0, 5, 26794881515, 0); // check
    const emitting = named(0, 4, 213611764, 0); // emit
    if (count == 2 && (checking || emitting) && helpFlag(1)) {
        usage();
        return 0;
    }
    if (count == 1 && (named(0, 9, 25534741799040239, 110) || named(0, 2, 5846, 0))) {
        println("doomc 0.1.0 (DOOM compiler)");
        return 0;
    }
    if (named(0, 16, 66858444264077925, 25828688808932325)) {
        if (count < 3 || count > 130) { return badArguments(); }
        return validatePackage(count);
    }
    if (named(0, 14, 65187185514321654, 3501178124270)) {
        if (count < 3) { return badArguments(); }
        return selectVersion(count);
    }
    if (named(0, 16, 56760768405549810, 25855218570393582)) {
        if (count != 3) { return badArguments(); }
        return discover();
    }
    if (named(0, 15, 66876242613130994, 447770179484025)) {
        if (count != 3) { return badArguments(); }
        return verifyRelease();
    }
    if (named(0, 12, 61290208565145827, 225997797)) {
        if (count < 3 || count > 4) { return badArguments(); }
        return writePackageMetadata(count, false);
    }
    if (named(0, 12, 63528746325127395, 225997797)) {
        if (count < 3 || count > 4) { return badArguments(); }
        return writePackageMetadata(count, true);
    }
    if (named(0, 3, 1848807, 0)) { return packageCommand(count); }
    if (checking) {
        if (count < 2) { return badArguments(); }
        let input = 1;
        const package = packageFlag(input);
        if (package) { input = input + 1; }
        if (input >= count) { return badArguments(); }
        const stdLocation = stdOption(input + 1, count);
        if (stdLocation.argument < -1) { return badArguments(); }
        return compile(input, -1, stdLocation, true, package);
    }
    if (emitting) {
        if (count < 4) { return badArguments(); }
        let input = 1;
        let native = false;
        if (named(1, 6, 1558493951844, 0)) {
            if (count < 6) { return badArguments(); }
            native = named(2, 7, 478626548774130, 0); // link-ir
            if (!native && !named(2, 8, 55705272114213477, 0)) { return badArguments(); }
            input = 3;
        }
        if (input >= count) { return badArguments(); }
        const package = packageFlag(input);
        if (package) { input = input + 1; }
        if (input + 2 >= count) { return badArguments(); }
        if (!(named(input + 1, 2, 5871, 0) || named(input + 1, 8, 25534505579985652, 0))) { return badArguments(); }
        const stdLocation = stdOption(input + 3, count);
        if (stdLocation.argument < -1) { return badArguments(); }
        return compile(input, input + 2, stdLocation, native, package);
    }

    // Keep the positional invocation used by earlier bootstrap generations.
    if (count == 2) { return compile(0, 1, StdLocation { argument: -1, directory: false }, false, false); }
    if (count == 3) { return compile(0, 1, StdLocation { argument: 2, directory: false }, false, false); }
    return badArguments();
}
