// Runs the C compiler, archiver, and linker.
import { clear, hasProgress, printProblem, show, showCount, styleOf } from "./terminal.dm";
import { Timings } from "./timings.dm";
import { ObjectFile } from "./assemble.dm";
import { HeaderReader } from "./cimport.dm";
import { writeCoff } from "./coff.dm";
import { linkCacheFlag } from "./crossfile.dm";
import { writeElf } from "./elf.dm";
import { canLink, hasPrebuilt, linkPrebuilt, linkProgram, linksForMac } from "./linking.dm";
import { Platform } from "./machine.dm";
import { writeMachO } from "./macho.dm";
import { START } from "./start.dm";
import { Options } from "./options.dm";
import * as packages from "./package.dm";
import { commandWords, findProgram, placeFrom, withSlashes } from "./paths.dm";
import {
    copyFile, createDirectories, exists, hardLink, metadata, readBytes, readDirectory, readText, removeFile, rename, writeAtomic, writeBytes, writeText,
} from "std/fs";
import { Fingerprint } from "std/hash";
import { encode } from "std/hex";
import { writeAll } from "std/io";
import { IoError, Processor, processor, System, system } from "std/os";
import * as path from "std/path";
import { Child, Command, environment, executablePath, id, Stream } from "std/process";
import { secureBytes } from "std/random";
import { processorCount } from "std/thread";
import { unixNanoseconds } from "std/time";

// "src/app.dm" to "app".
export function stem(path: str): String {
    const slash = path.lastIndexOf("/");
    const name = slash == null ? path : path[slash! + 1..];
    return String.from(name.stripSuffix(".dm") ?? name);
}

// The system a program is built for.
export function targetSystem(options: &Options): System {
    const target = options.target.asStr();
    if (target.length == 0) { return system(); }
    if (target.contains("windows") || target.contains("mingw")) { return System.Windows; }
    if (target.contains("darwin") || target.contains("macos")) { return System.MacOs; }
    if (target.contains("wasi")) { return System.Wasi; }
    return target.contains("linux") ? System.Linux : System.Other;
}

export function targetPlatform(options: &Options): Platform {
    const target = options.target.asStr();
    const found = match (target.split("-").next() ?? "") {
        "" => processor(),
        "x86_64" | "amd64" => Processor.X86_64,
        "aarch64" | "arm64" => Processor.Arm64,
        _ => Processor.Other,
    };
    return Platform { processor: found, system: targetSystem(options) };
}

// Whether pointers of a target have 32 bits.
export function hasShortPointers(target: str): bool {
    const processor = target.split("-").next() ?? "";
    return ["wasm32", "riscv32", "arm", "i386", "i586", "i686", "x86", "mips", "powerpc", "thumb"].iterate()
        .some((name) => processor == *name) || processor.startsWith("armv") || processor.startsWith("thumbv");
}

function runCommand(command: &mut Command, what: str): bool {
    return match (spawnTool(command)) {
        Ok(child) => {
            let own = child;
            finishTool(&mut own)
        },
        Err(error) => {
            printProblem(`cannot run ${what}: ${error}`);
            false
        },
    };
}

// Messages of the C compiler must not end up in the progress line.
function spawnTool(command: &mut Command): Result<Child, IoError> {
    if (hasProgress()) {
        command.stderr(Stream.Pipe);
        if (styleOf(2).enabled) { command.arg("-fdiagnostics-color=always"); }
    }
    return command.spawn();
}

function finishTool(child: &mut Child): bool {
    if (hasProgress()) {
        let text = Vector<u8>.new();
        while ((child.readError(65536, &mut text).ok() ?? 0) > 0) {}
        if (!text.isEmpty()) {
            clear();
            const _ = writeAll(2, &text);
        }
    }
    return (child.wait().ok() ?? 1) == 0;
}

// Start a command line from space-separated words.
function splitCommand(text: str): Command {
    const words = commandWords(text);
    let command = Command.new(&words[0]);
    for (const word of words[1..]) { command.arg(word); }
    return command;
}

export function compilerCommand(options: &Options): Command {
    let command = splitCommand(&options.cc);
    if (options.target.length > 0) { command.arg(`--target=${options.target}`); }
    if (options.freestanding) {
        // Loops must not become calls to the functions they implement.
        for (const flag of ["-ffreestanding", "-fno-builtin", "-DDOOM_FREESTANDING"]) { command.arg(*flag); }
    }
    return command;
}

// What the C compiler says about itself. Every answer is kept until the
// compiler changes, because asking takes longer than most other steps.
export function compilerAnswer(options: &Options, question: str): String {
    const words = commandWords(&options.cc);
    let key = Fingerprint.new();
    for (const text of [question, options.cc.asStr(), options.target.asStr(), describeFile(&words[0]).asStr()]) { key.update(`${text}\0`.bytes()); }
    for (const flag of &options.flags) { key.update(`${flag}\0`.bytes()); }
    const digest = key.finish();
    const cache = packages.cacheDirectory().ok();
    const file = cache == null ? String.new() : `${cache!}/compiler-${digest[0].toBase(16)}`;
    const known = file.isEmpty() ? null : readText(&file).ok();
    if (known != null) { return known!; }
    let command = compilerCommand(options);
    for (const flag of &options.flags) { command.arg(flag); }
    for (const word of question.split(" ")) { command.arg(word); }
    command.stderr(Stream.Discard);
    const result = command.output().ok();
    if (result == null || result!.status != 0) { return String.new(); }
    const answer = withSlashes(String.fromUtf8Lossy(&result!.stdout).trim());
    if (cache != null && createDirectories(&cache!).isOk()) { const _ = writeAtomic(&file, answer.bytes()); }
    return answer;
}

// Whether programs for Windows use the libraries and linker of Visual Studio.
// Clang from llvm.org does, and Clang from MSYS2 or Zig uses those of MinGW.
export function isMicrosoft(options: &Options): bool {
    return targetSystem(options) == System.Windows && compilerAnswer(options, "-dumpmachine").contains("msvc");
}

// Clang from llvm.org comes with `llvm-ar` only.
function findArchiver(options: &Options): String {
    // Git and other programs bring an `ar` that does not know Windows paths.
    const compiler = system() == System.Windows ? findProgram(&commandWords(&options.cc)[0]) : null;
    const near = compiler == null ? null : findProgram(path.join(path.directory(&compiler!), "llvm-ar"));
    if (near != null) { return near!; }
    return String.from(findProgram("ar") == null && findProgram("llvm-ar") != null ? "llvm-ar" : "ar");
}

// Reads C headers like the generated C would.
export function headerReader(options: &Options): HeaderReader {
    let reader = HeaderReader.new();
    reader.command = commandWords(&options.cc);
    if (options.target.length > 0) { reader.command.push(`--target=${options.target}`); }
    for (const flag of &options.flags) { reader.command.push(flag.clone()); }
    reader.windows = targetSystem(options) == System.Windows;
    return reader;
}

export function programCommand(options: &Options, home: str, program: str): Command {
    if (options.runner.length == 0) {
        const own = canStart(options) && isNative(options, home) ? executablePath().ok() : null;
        if (own == null) { return Command.new(program); }
        let command = Command.new(&own!);
        command.arg(START);
        command.arg(program);
        return command;
    }
    let command = splitCommand(&options.runner);
    command.arg(program);
    return command;
}

// Flags against mistakes of C compilers. Clang 21 on macOS believes that `i > n`
// never holds in a loop up to `n + k`, and removes what depends on it. This turns
// off the step that does so, which made none of our programs slower.
export function safeFlags(options: &Options): Vector<String> {
    const isClang = compilerAnswer(options, "--version").contains("clang");
    return isClang ? ["-mllvm", SAFE].map((flag) => flag.toString()) : Vector.new();
}

const SAFE: str = "-enable-constraint-elimination=false";

// The same for a linker that optimizes, which the C compiler does not tell.
export function safeLinkFlag(options: &Options): String {
    if (targetSystem(options) == System.MacOs) { return `-Wl,-mllvm,${SAFE}`; }
    return isMicrosoft(options) ? `-Wl,/mllvm:${SAFE}` : `-Wl,-plugin-opt=${SAFE}`;
}

// Flags for generated C and the runtime.
function compileFlags(options: &Options, home: str): Vector<String> {
    let flags = Vector<String>.new();
    for (const flag of ["-std=gnu11", "-w", "-fno-strict-aliasing", "-fwrapv"]) { flags.push(String.from(*flag)); }
    flags.push(`-I${home}/runtime`);
    // Columns would refer to the generated C.
    const mode: []str = options.release ? ["-O2"] : ["-O0", "-g", "-gno-column-info"];
    for (const flag of mode) { flags.push(String.from(*flag)); }
    const platform = targetPlatform(options);
    if (platform.system == System.Linux && platform.processor == Processor.Arm64 && isNative(options, home)) {
        // Otherwise atomic operations call a library that our linker does not read.
        flags.push(String.from("-mno-outline-atomics"));
    }
    if (options.emit == "shared" && targetSystem(options) != System.Windows) { flags.push(String.from("-fPIC")); }
    if (options.emit == "shared") { flags.push(String.from("-DDOOM_SHARED")); }
    for (const list of [&options.crossFile, &options.flags]) { for (const flag of *list) { flags.push(flag.clone()); } }
    return flags;
}

// One C file on its way to an object file.
struct Unit {
    source: String;
    object: String;
    // Where a finished object belongs in the cache.
    target: String;
    optimize: bool;
}

// Turns C files into objects. Objects with the same source, flags, and C
// compiler as before come from a cache.
export struct Objects {
    options: &Options;
    home: String;
    directory: String;
    cache: String;
    flags: Vector<String>;
    // Only for what is optimized.
    safe: Vector<String>;
    // Everything that affects an object apart from its source.
    context: Fingerprint;
    pending: Vector<Unit>;
    // Object files in the order they were added.
    files: Vector<String>;

    function new(options: &Options, home: str, directory: str): Objects {
        const flags = compileFlags(options, home);
        let context = Fingerprint.new();
        context.update(`${options.cc}\0${options.target}\0${options.freestanding}\0${describeFile(&commandWords(&options.cc)[0])}\0`.bytes());
        for (const flag of &flags) { context.update(`${flag}\0`.bytes()); }
        const safe = safeFlags(options);
        for (const flag of &safe) { context.update(`${flag}\0`.bytes()); }
        const header = readBytes(`${home}/runtime/doom_rt.h`).ok() ?? Vector<u8>.new();
        context.update(&header);
        const cache = packages.cacheDirectory().ok() ?? String.new();
        let objects = `${cache}/objects`;
        if (cache.isEmpty() || createDirectories(&objects).isErr()) { objects = String.new(); }
        return Objects {
            options: options, home: String.from(home), directory: String.from(directory), cache: objects, flags: flags, safe: safe, context: context,
            pending: Vector.new(), files: Vector.new(),
        };
    }

    // Add generated text that only includes the header of the runtime.
    function addText(self: &mut Objects, name: str, text: str, optimize: bool): Result<void, String> {
        let state = self.context.clone();
        state.update((optimize ? "+" : "-").bytes());
        state.update(text.bytes());
        const digest = state.finish();
        const target = self.cache.isEmpty() ? String.new() : `${self.cache}/${digest[0].toBase(16)}-${digest[1].toBase(16)}.o`;
        if (!target.isEmpty() && exists(&target)) {
            self.files.push(target);
            return Ok();
        }
        const source = `${self.directory}/${name}.c`;
        writeText(&source, text).mapErr((_) => `cannot write '${source}'`)?;
        const object = target.isEmpty() ? `${self.directory}/${name}.o` : `${target}.${id()}`;
        self.files.push(target.isEmpty() ? object.clone() : target.clone());
        self.pending.push(Unit { source: source, object: object, target: target, optimize: optimize });
        return Ok();
    }

    // Add a file that can include others. It is compiled every time.
    function addFile(self: &mut Objects, path: str): void {
        const object = `${self.directory}/native-${self.files.length}.o`;
        self.files.push(object.clone());
        self.pending.push(Unit { source: String.from(path), object: object, target: String.new(), optimize: false });
    }

    // Compile what is missing, several files at a time.
    function compile(self: &mut Objects): Result<void, String> {
        const limit = self.options.jobs == 0 ? processorCount() : self.options.jobs;
        let running = Vector<Child>.new();
        let next: usize = 0;
        let ok = true;
        if (self.pending.length > 0) { showCount("compiling", 0, self.pending.length); }
        while (running.length > 0 || ok && next < self.pending.length) {
            if (ok && next < self.pending.length && running.length < limit) {
                const unit = &self.pending[next];
                let command = compilerCommand(self.options);
                for (const flag of &self.flags) { command.arg(flag); }
                if (unit.optimize) { command.arg("-O2"); }
                if (unit.optimize || self.options.release) { for (const flag of &self.safe) { command.arg(flag); } }
                for (const argument of ["-c", "-o", unit.object.asStr(), unit.source.asStr()]) { command.arg(*argument); }
                running.push(spawnTool(&mut command).mapErr((error) => `cannot run the C compiler '${self.options.cc}': ${error}`)?);
                next += 1;
                continue;
            }
            let child = running.removeAt(0);
            if (!finishTool(&mut child)) { ok = false; }
            showCount("compiling", next - running.length, self.pending.length);
        }
        for (const unit of &self.pending) {
            if (unit.target.isEmpty()) { continue; }
            // Another process may have stored the same object, and may be
            // linking it now. Windows cannot open a file that is replaced at
            // that moment, so only disks without links get a real move.
            const stored = exists(&unit.target) || ok && (hardLink(&unit.object, &unit.target).isOk() || exists(&unit.target)
                || rename(&unit.object, &unit.target).isOk());
            const _ = removeFile(&unit.object);
            ok = ok && stored;
        }
        if (ok && self.pending.length > 0 && !self.cache.isEmpty()) { prune(&self.cache); }
        return ok ? Ok() : Err(String.from("the C compiler failed"));
    }
}

// Size and age of a program, which change when it is updated.
export function describeFile(command: str): String {
    const path = findProgram(command);
    return path == null ? String.new() : describePath(&path!);
}

function describePath(path: str): String {
    return match (metadata(path)) {
        Ok(info) => `${path} ${info.size} ${info.modified}`,
        Err(_) => String.new(),
    };
}

const DAY: i64 = 86400000000000;

// Once a day, delete objects and programs that are older than a month.
export function prune(cache: str): void {
    const marker = `${cache}/pruned`;
    const now = unixNanoseconds();
    const last = metadata(&marker);
    if (last.isOk() && now - last!.modified < DAY) { return; }
    const _ = writeText(&marker, "");
    for (const name of (readDirectory(cache).ok() ?? Vector<String>.new()).iterate()) {
        const path = `${cache}/${name}`;
        const info = metadata(&path);
        if (info.isOk() && now - info!.modified > 30 * DAY) { const _ = removeFile(&path); }
    }
}

// A translated program: C files, or machine code.
export enum Translation {
    Units(files: Vector<String>),
    Machine(object: ObjectFile),
}

// Tells the runtime that no C compiler puts its functions in place of calls.
const SEPARATE: str = "-DDOOM_RT_SEPARATE";

// What programs with machine code of this compiler call.
export function supportFile(home: str): String {
    return `${home}/runtime/doom_rt_native.c`;
}

// Whether the compiler can write the machine code of a program itself.
export function isNative(options: &Options, home: str): bool {
    const platform = targetPlatform(options);
    const runsOnce = options.command == "run" || options.command == "test" || options.command == "eval";
    // Without a C compiler, this is the only way.
    const isAlone = hasPrebuilt(home) && findProgram(&commandWords(&options.cc)[0]) == null;
    // Programs that someone keeps should work in debuggers, or be as fast as
    // Clang can make them. Debuggers know nothing about ours on Windows, and on
    // macOS, libraries and C files take the linker of the system.
    const isBuilt = (options.command == "build" || options.command == "bench") && options.emit == "exe" && !options.freestanding;
    const isReadable = !options.release && platform.system != System.Windows;
    const isLinked = platform.system != System.MacOs || linksForMac(options) && options.links.isEmpty() && options.native.isEmpty();
    const isKept = isBuilt && isLinked && (isReadable || isAlone);
    if (options.backend == "c" || options.backend.isEmpty() && !runsOnce && !isKept) { return false; }
    const isKnown = (platform.processor == Processor.Arm64 || platform.processor == Processor.X86_64)
        && (options.freestanding || [System.MacOs, System.Linux, System.Windows].contains(&platform.system));
    // Android has a C library and a loader of its own, and x32 other pointers.
    if (options.target.contains("android") || options.target.endsWith("x32")) { return false; }
    // Flags for the C compiler can change what a program does. Without a
    // system, they describe the processor.
    return isKnown && (options.flags.isEmpty() || options.freestanding) && (options.emit == "exe" || options.emit == "lib")
        && exists(supportFile(home));
}

// Whether someone can use a debugger on a program with machine code of this
// compiler. Programs that run only once are ready sooner without it.
export function isDescribed(options: &Options): bool {
    return options.command == "build" && !options.release && targetSystem(options) != System.Windows;
}

// Whether `doom` loads a program into a process of its own.
function canStart(options: &Options): bool {
    return options.target.isEmpty() && options.runner.isEmpty() && system() == System.MacOs && processor() == Processor.Arm64;
}

// An object file for the linker of a system.
export function objectBytes(program: &ObjectFile, platform: Platform): Vector<u8> {
    return match (platform.system) {
        MacOs => writeMachO(program, platform.processor),
        Windows => writeCoff(program, platform.processor),
        _ => writeElf(program, platform.processor),
    };
}

// Compile the runtime for programs with machine code of this compiler.
export function compileRuntime(options: &Options, home: str, directory: str): Result<Vector<String>, String> {
    let objects = Objects.new(options, home, directory);
    // No linker of ours keeps what debuggers could know about it.
    for (const flag of ["-g0", SEPARATE]) {
        objects.flags.push(String.from(*flag));
        objects.context.update((*flag).bytes());
    }
    for (const (name, file) of [("support", supportFile(home)), ("runtime", `${home}/runtime/doom_rt.c`)]) {
        objects.addText(*name, &readText(file).mapErr((_) => `cannot read '${file}'`)?, true)?;
    }
    objects.compile()?;
    return Ok(objects.files);
}

// Turn a translated program into the requested artifact.
export function compileProgram(options: &Options, home: str, program: &Translation, directory: str, output: str): Result<void, String> {
    let timings = Timings.new(options.timings);
    match (program) {
        Machine(object) => {
            if (linkPrebuilt(options, home, object, output).isOk()) {
                timings.mark("link");
                return Ok();
            }
        },
        Units(_) => {},
    }
    let objects = Objects.new(options, home, directory);
    const name = stem(&options.input);
    match (program) {
        Units(units) => {
            for (const i of 0..units.length) {
                objects.addText(units.length == 1 ? name.clone() : `${name}-${i}`, &units[i], options.release)?;
            }
        },
        Machine(object) => {
            objects.flags.push(String.from(SEPARATE));
            objects.context.update(SEPARATE.bytes());
            // The first file is only written for the linker of the system.
            objects.files.push(`${directory}/${name}.o`);
            const support = supportFile(home);
            objects.addText("support", &readText(&support).mapErr((_) => `cannot read '${support}'`)?, true)?;
        },
    }
    if (options.emit == "obj") {
        objects.compile()?;
        copyFile(&objects.files[0], output).mapErr((_) => `cannot write '${output}'`)?;
        return Ok();
    }
    const runtime = `${home}/runtime/${options.freestanding ? "doom_rt_bare.c" : "doom_rt.c"}`;
    // Programs rarely step through the runtime, so it is always fast.
    objects.addText("runtime", &readText(&runtime).mapErr((_) => `cannot read '${runtime}'`)?, true)?;
    for (const item of &options.native) { objects.addFile(item); }
    objects.compile()?;
    timings.mark("compile C");

    match (program) {
        Machine(object) => {
            if (canLink(options)) {
                const linked = linkProgram(options, home, &objects, object, directory, output);
                if (linked.isOk()) {
                    timings.mark("link");
                    return Ok();
                }
                const reason = linked.err()!;
                if (options.timings) { printProblem(`using the linker of the system because of ${reason}`); }
            }
            writeBytes(&objects.files[0], &objectBytes(object, targetPlatform(options))).mapErr((_) => `cannot write '${objects.files[0]}'`)?;
        },
        Units(_) => {},
    }

    if (options.emit == "lib") {
        // A static library also carries the runtime and the C parts of packages.
        const _ = removeFile(output);
        let archive = Command.new(environment("DOOM_AR") ?? findArchiver(options));
        archive.arg("rcs");
        archive.arg(output);
        for (const file of &objects.files) { archive.arg(file); }
        return runCommand(&mut archive, "ar") ? Ok() : Err(String.from("cannot create the library"));
    }
    show(options.release ? "optimizing" : "linking");
    const linked = linkFiles(options, &objects.files, output, false);
    timings.mark("link");
    return linked ? Ok() : Err(String.from("cannot link the program"));
}

// Use the linker of the system. A base for other programs is small and keeps
// nothing for debuggers.
export function linkFiles(options: &Options, files: &Vector<String>, output: str, isBase: bool): bool {
    let link = compilerCommand(options);
    if (options.emit == "shared") { link.arg("-shared"); }
    if (!options.release && !isBase) { link.arg("-g"); }
    for (const flag of &options.flags) { link.arg(flag); }
    if (!options.crossFile.isEmpty()) {
        link.arg("-O2");
        for (const flag of &options.crossFile) { link.arg(flag); }
        link.arg(safeLinkFlag(options));
        const cache = linkCacheFlag(options);
        if (cache != null) { link.arg(&cache!); }
    }
    link.arg("-o");
    link.arg(output);
    const forMicrosoft = !options.freestanding && isMicrosoft(options);
    for (const file of files) {
        // That linker takes everything after a leading slash for an option.
        link.arg(forMicrosoft && file.startsWith("/") ? file.replace("/", "\\") : file.clone());
    }
    for (const item of &options.links) {
        // These are parts of the C library there.
        if (forMicrosoft && (item == "-lm" || item == "-lpthread" || item == "-pthread")) { continue; }
        link.arg(item);
    }
    // Windows and WebAssembly reserve small stacks unless told otherwise.
    const flags: []str = options.freestanding ? ["-nostdlib"] : match (targetSystem(options)) {
        Windows => ["-lws2_32", "-lbcrypt", "-ladvapi32"],
        Wasi => ["-Wl,-z,stack-size=8388608"],
        _ => ["-lm", "-pthread"],
    };
    for (const flag of flags) { link.arg(*flag); }
    if (!options.freestanding && targetSystem(options) == System.Windows) {
        link.arg(forMicrosoft ? "-Wl,/STACK:8388608" : "-Wl,--stack,8388608");
        if (!options.console && options.emit == "exe") {
            // That linker would look for WinMain.
            link.arg(forMicrosoft ? "-Wl,/SUBSYSTEM:WINDOWS,/ENTRY:mainCRTStartup" : "-mwindows");
        }
    }
    if (isBase && !forMicrosoft) { link.arg("-s"); }
    if (forMicrosoft) {
        // Numbers with 128 bits need functions that only Clang has.
        const builtins = compilerAnswer(options, "-rtlib=compiler-rt -print-libgcc-file-name");
        if (builtins.endsWith(".lib") && exists(&builtins)) { link.arg(&builtins); }
    }
    return runCommand(&mut link, &options.cc);
}

// A new name in the place for temporary files. Processes that were killed leave
// theirs behind, and the system uses their numbers again.
export function temporaryDirectory(): String {
    let random: [u8; 8] = [0; 8];
    const isRandom = secureBytes(&mut random).isOk();
    const base = placeFrom("TMPDIR") ?? placeFrom("TEMP") ?? String.from("/tmp");
    return `${base.stripSuffix("/") ?? base.asStr()}/doom-${isRandom ? encode(&random) : `${id()}`}`;
}
