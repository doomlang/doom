// Puts programs together without running the linker of the system, and without a
// C compiler if the runtime came ready-made with DOOM.
import { ObjectFile, Section } from "./assemble.dm";
import { linkForLinux, SharedLibrary } from "./elflink.dm";
import { link as linkObjects } from "./linker.dm";
import { Options } from "./options.dm";
import { baseSource, linkOnBase, runtimeNames } from "./pelink.dm";
import { compilerAnswer, compileRuntime, isDescribed, linkFiles, Objects, targetPlatform, targetSystem } from "./toolchain.dm";
import { copyFile, createDirectories, exists, readBytes, readText, removeFile, setMode, writeAtomic, writeBytes, writeText } from "std/fs";
import { Fingerprint } from "std/hash";
import { Processor, processor, System, system } from "std/os";
import { fileName } from "std/path";

// Whether this compiler can link programs for macOS. It reads the names of the
// system library, so that only works on a Mac.
export function linksForMac(options: &Options): bool {
    return system() == System.MacOs && targetSystem(options) == System.MacOs && !options.freestanding;
}

// Whether a program with machine code of this compiler may need no other linker.
export function canLink(options: &Options): bool {
    const target = targetPlatform(options).system;
    const isKnown = linksForMac(options) || !options.freestanding && (target == System.Linux || target == System.Windows);
    // The linker of the system keeps what debuggers know about C files.
    const isPlain = options.links.isEmpty() && (options.native.isEmpty() || !isDescribed(options));
    return isKnown && isPlain && options.emit == "exe";
}

function readObject(path: str): Result<Vector<u8>, String> {
    return readBytes(path).mapErr((_) => `the unreadable file '${path}'`);
}

function write(output: str, bytes: []u8): Result<void, String> {
    // Systems remember what they know about a file that ran before.
    const _ = removeFile(output);
    writeBytes(output, bytes).mapErr((_) => `the unwritable file '${output}'`)?;
    return setMode(output, 0o755).mapErr((_) => `the permissions of '${output}'`);
}

// Link a program with the objects of its C files, unless it needs more. The
// first of the objects stands for the program itself.
export function linkProgram(
    options: &Options, home: str, objects: &Objects, program: &ObjectFile, directory: str, output: str,
): Result<void, String> {
    const files = objects.files[1..];
    if (targetSystem(options) == System.Windows) { return linkForWindows(options, home, objects, program, directory, output); }
    return linkObjectFiles(options, program, files, output);
}

function linkObjectFiles(options: &Options, program: &ObjectFile, files: []String, output: str): Result<void, String> {
    let objects = Vector<Vector<u8>>.new();
    for (const file of files) { objects.push(readObject(file)?); }
    const bytes = targetSystem(options) == System.MacOs ? linkObjects(program, &objects, fileName(output), targetPlatform(options).processor)?
        : linkWithLibraries(options, program, &objects)?;
    return write(output, &bytes);
}

// Functions of the C library that operators and the standard library need.
const C_FUNCTIONS: []str = [
    "acos", "asin", "atan", "atan2", "cbrt", "ceil", "cos", "exp", "fabs", "floor", "fmod", "fmodf", "hypot", "log", "log10", "log2",
    "memmove", "pow", "round", "sin", "sqrt", "tan", "trunc",
];

// What a base for programs on Windows lists.
function baseNames(files: []String): Result<Vector<String>, String> {
    let names: Vector<String> = C_FUNCTIONS.iterate().map((name) => name.toString()).collect();
    for (const file of files) { for (const name of runtimeNames(&readObject(file)?).intoIterator()) { names.push(name); } }
    names.sort();
    return Ok(names);
}

// Link a base with the linker of the system.
function makeBase(options: &Options, home: str, names: &Vector<String>, files: []String, directory: str, base: str): Result<void, String> {
    let parts = Objects.new(options, home, directory);
    parts.addText("base", &baseSource(names), true)?;
    parts.compile()?;
    for (const file of files) { parts.files.push(file.clone()); }
    const fresh = `${directory}/base.exe`;
    if (!linkFiles(options, &parts.files, &fresh, true)) { return Err(String.from("a base that cannot be linked")); }
    return writeAtomic(base, &readObject(&fresh)?).mapErr((_) => String.from("an unwritable base"));
}

// Programs for Windows continue one that only has the runtime. The linker of
// the system makes it once.
function linkForWindows(
    options: &Options, home: str, objects: &Objects, program: &ObjectFile, directory: str, output: str,
): Result<void, String> {
    if (objects.cache.isEmpty()) { return Err(String.from("a missing cache")); }
    const files = objects.files[1..];
    let names = baseNames(files)?;
    const count = names.length;
    for (const symbol of &program.symbols) { if (symbol.section == Section.Elsewhere && !names.contains(&symbol.name)) { names.push(symbol.name.clone()); } }
    if (names.length > count) { names.sort(); }
    let key = objects.context.clone();
    for (const list of [files, &names]) { for (const text of *list) { key.update(`${text}\0`.bytes()); } }
    const digest = key.finish();
    const base = `${objects.cache}/${digest[0].toBase(16)}-${digest[1].toBase(16)}.exe`;
    if (!exists(&base)) { makeBase(options, home, &names, files, directory, &base)?; }
    return write(output, &linkOnBase(&readObject(&base)?, &names, program, targetPlatform(options).processor, options.console)?);
}

// The ready-made runtime

// Where the runtime of a release is. The name depends on its source, so nobody
// uses one that does not fit.
function prebuiltDirectory(home: str): Result<String, String> {
    let key = Fingerprint.new();
    for (const name of ["doom_rt.h", "doom_rt.c", "doom_rt_native.c"]) { key.update(&readObject(`${home}/runtime/${*name}`)?); }
    return Ok(`${home}/prebuilt/${key.finish()[0].toBase(16)}`);
}

// Whether programs can do without a C compiler.
export function hasPrebuilt(home: str): bool {
    const place = prebuiltDirectory(home);
    return place.isOk() && exists(`${place!}`);
}

// Link a program with the runtime that came with DOOM. That one is for this
// computer, and for programs that nobody asked something special for.
export function linkPrebuilt(options: &Options, home: str, program: &ObjectFile, output: str): Result<void, String> {
    const isCommon = options.target.isEmpty() && options.cc == "clang" && options.flags.isEmpty() && options.native.isEmpty();
    if (!isCommon || !canLink(options) || !exists(`${home}/prebuilt`)) { return Err(String.from("no runtime for it")); }
    const place = prebuiltDirectory(home)?;
    if (system() == System.Windows) {
        const names = readText(`${place}/names`).mapErr((_) => String.from("a missing list"))?.lines().map((line) => line.toString()).collect();
        return write(output, &linkOnBase(&readObject(`${place}/base`)?, &names, program, processor(), options.console)?);
    }
    return linkObjectFiles(options, program, &[`${place}/support.o`, `${place}/runtime.o`], output);
}

// Compile the runtime for a release, into the library at `home`.
export function makePrebuilt(options: &Options, home: str, directory: str): Result<void, String> {
    const place = prebuiltDirectory(home)?;
    createDirectories(&place).mapErr((_) => `cannot create '${place}'`)?;
    const files = compileRuntime(options, home, directory)?;
    if (system() != System.Windows) {
        for (const n of 0..2 as usize) { copyFile(&files[n], `${place}/${["support", "runtime"][n]}.o`).mapErr((_) => `cannot write to '${place}'`)?; }
        return Ok();
    }
    const names = baseNames(&files)?;
    makeBase(options, home, &names, &files, directory, `${place}/base`)?;
    return writeText(`${place}/names`, names.join("\n")).mapErr((_) => `cannot write to '${place}'`);
}

// Linux

function usesMusl(options: &Options, isArm: bool): bool {
    if (options.cc.contains("musl") || options.target.contains("musl")) { return true; }
    const machine = compilerAnswer(options, "-dumpmachine");
    if (!machine.isEmpty()) { return machine.contains("musl"); }
    const name = isArm ? "aarch64" : "x86_64";
    return exists(`/lib/ld-musl-${name}.so.1`) && !exists(isArm ? "/lib/ld-linux-aarch64.so.1" : "/lib64/ld-linux-x86-64.so.2");
}

// A C compiler knows best where libraries are. Without one, look where
// systems keep them.
function findLibrary(options: &Options, name: str, isArm: bool): String | null {
    const place = compilerAnswer(options, `-print-file-name=${name}`);
    if (place.contains("/")) { return place; }
    if (!place.isEmpty()) { return null; }
    const triple = isArm ? "aarch64-linux-gnu" : "x86_64-linux-gnu";
    for (const directory of [`/lib/${triple}`, `/usr/lib/${triple}`, "/lib64".toString(), "/usr/lib64".toString(), "/lib".toString(), "/usr/lib".toString()]) {
        const file = `${directory}/${name}`;
        if (exists(&file)) { return file; }
    }
    return null;
}

// Programs for Linux need the C library, and the loader that belongs to it.
function linkWithLibraries(options: &Options, program: &ObjectFile, objects: &Vector<Vector<u8>>): Result<Vector<u8>, String> {
    const platform = targetPlatform(options);
    const isArm = platform.processor == Processor.Arm64;
    const isMusl = usesMusl(options, isArm);
    // Everything of musl is in one file. Older versions of glibc have more.
    const names: []str = isMusl ? ["libc.so"]
        : isArm ? ["libc.so.6", "libm.so.6", "ld-linux-aarch64.so.1", "libpthread.so.0", "libdl.so.2"]
        : ["libc.so.6", "libm.so.6", "libpthread.so.0", "libdl.so.2"];
    let libraries = Vector<SharedLibrary>.new();
    for (const name of names) {
        const place = findLibrary(options, *name, isArm) ?? continue;
        libraries.push(SharedLibrary { bytes: readBytes(&place).mapErr((_) => `the unreadable file '${place}'`)?, path: place });
    }
    if (libraries.isEmpty()) { return Err(String.from("a C library in an unknown place")); }
    const loader = isMusl ? (isArm ? "/lib/ld-musl-aarch64.so.1" : "/lib/ld-musl-x86_64.so.1")
        : isArm ? "/lib/ld-linux-aarch64.so.1" : "/lib64/ld-linux-x86-64.so.2";
    if (options.target.isEmpty() && !exists(loader)) { return Err(String.from("a loader in an unknown place")); }
    return linkForLinux(program, objects, &libraries, loader, platform.processor);
}
