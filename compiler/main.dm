// The `doom` command.
import { Compiler } from "./compiler.dm";
import * as driver from "./driver.dm";
import { Entry } from "./driver.dm";
import { format } from "./format.dm";
import * as lint from "./lint.dm";
import * as packages from "./package.dm";
import { Graph } from "./package.dm";
import * as server from "./server.dm";
import { Severity, Sources } from "./source.dm";
import { printError, readInput } from "std/io";
import { args, Command, environment, executablePath, id } from "std/process";
import { writeJsonText } from "std/json";
import { IoError, System, system } from "std/os";
import { fileName, relative } from "std/path";
import { canonicalPath, createDirectories, exists, isDirectory, readBytes, readDirectory, readText, removeFile, removeTree, writeText } from "std/fs";

export const VERSION = "0.3.0";

function usage(): String {
    return `usage: doom <command> [options]

commands:
  check [FILE]          report errors without building
  build [FILE]          build a program or library
  run [FILE] [ARGS]     build and run a program
  test [FILE | DIR]...  run the tests in files or directories
  fmt [FILE | DIR]      format source files, or report them with --check
  init [DIR]            create a package, or a library with --lib
  add NAME              add a dependency from --path DIR, --git URL, or --version RANGE
  remove NAME           remove a dependency
  update                move locked dependencies to their newest versions
  tree                  show the packages of a program
  publish               copy the package into the registry at DOOM_REGISTRY
  lsp                   serve editors over standard input and output
  version               print the version
  help                  print this text

Without FILE, check, build, run, and test use the package around the current
directory, which is described by its doom.toml.

build options:
  -o PATH               output path
  --emit KIND           exe, obj, lib, shared, c, or header
  --release             optimize
  --target TRIPLE       build for another system, such as x86_64-linux-gnu
  --cc COMMAND          C compiler, clang by default. Try "zig cc" for other systems
  --runner COMMAND      start built programs with a command, such as an emulator
  --cflag FLAG          pass a flag to the C compiler
  --link FILE           add an object file, library, or linker flag
  --freestanding        build without an operating system or C library
  --locked              fail instead of changing doom.lock
`;
}

struct Options {
    command: String;
    input: String;
    output: String;
    emit: String;
    target: String;
    cc: String;
    runner: String;
    flags: Vector<String>;
    links: Vector<String>;
    rest: Vector<String>;
    // Every path that was given. `input` is the last one.
    paths: Vector<String>;
    release: bool;
    // Report instead of writing.
    checkOnly: bool;
    locked: bool;
    // Build without an operating system.
    freestanding: bool;
    library: bool;
    // Where a new dependency comes from.
    origin: Map<String, String>;
    // C sources of packages.
    native: Vector<String>;
    graph: Graph;
}

function parseOptions(all: []String): Result<Options, String> {
    let options = Options {
        command: all.length > 0 ? all[0].clone() : String.from("help"),
        input: String.new(),
        output: String.new(),
        emit: String.from("exe"),
        target: String.new(),
        cc: environment("DOOM_CC") ?? String.from("clang"),
        runner: String.new(),
        flags: Vector.new(),
        links: Vector.new(),
        rest: Vector.new(),
        paths: Vector.new(),
        release: false,
        checkOnly: false,
        locked: false,
        freestanding: false,
        library: false,
        origin: Map.new(),
        native: Vector.new(),
        graph: Graph.new(),
    };
    let i: usize = 1;
    while (i < all.length) {
        const item = all[i].asStr();
        i += 1;
        if (item == "--release") {
            options.release = true;
            continue;
        }
        if (item == "--check") {
            options.checkOnly = true;
            continue;
        }
        if (item == "--freestanding") {
            options.freestanding = true;
            continue;
        }
        if (item == "--locked") {
            options.locked = true;
            continue;
        }
        if (item == "--lib") {
            options.library = true;
            continue;
        }
        // `doom run` passes everything after the program on to it.
        if (options.command == "run" && (item == "--" || !item.startsWith("-") && !item.endsWith(".dm"))) {
            if (item != "--") { options.rest.push(String.from(item)); }
            while (i < all.length) {
                options.rest.push(all[i].clone());
                i += 1;
            }
            continue;
        }
        if (!item.startsWith("-") || item == "-") {
            options.input = String.from(item);
            options.paths.push(String.from(item));
            if (options.command == "run") {
                while (i < all.length) {
                    options.rest.push(all[i].clone());
                    i += 1;
                }
            }
            continue;
        }
        if (i == all.length) { return Err(`option '${item}' needs a value`); }
        const value = all[i].clone();
        i += 1;
        match (item) {
            "-o" => { options.output = value; },
            "--emit" => { options.emit = value; },
            "--target" => { options.target = value; },
            "--cc" => { options.cc = value; },
            "--runner" => { options.runner = value; },
            "--cflag" => { options.flags.push(value); },
            "--link" => { options.links.push(value); },
            "--path" | "--git" | "--tag" | "--branch" | "--commit" | "--version" => {
                options.origin.set(String.from(item[2..]), value);
            },
            _ => { return Err(`unknown option '${item}'`); },
        }
    }
    return Ok(options);
}

// Directory that holds `std` and `runtime`.
function findHome(): Result<String, String> {
    const custom = environment("DOOM_HOME");
    if (custom != null) { return Ok(custom!); }
    const path = executablePath();
    const program = match (path) {
        Ok(path) => canonicalPath(&path).ok() ?? path,
        Err(error) => { return Err(`cannot locate the compiler: ${error}`); },
    };
    let directory = parent(&program);
    while (directory.length > 0) {
        for (const candidate of [directory.clone(), `${directory}/lib/doom`]) {
            if (exists(`${candidate}/std/prelude.dm`)) { return Ok(candidate.clone()); }
        }
        directory = parent(&directory);
    }
    return Err(String.from("cannot find the standard library, set DOOM_HOME"));
}

function parent(path: str): String {
    const slash = path.lastIndexOf("/") ?? path.lastIndexOf("\\") ?? 0;
    return String.from(path[..slash]);
}

// "src/app.dm" to "app".
function stem(path: str): String {
    const slash = path.lastIndexOf("/");
    const name = slash == null ? path : path[slash! + 1..];
    return String.from(name.stripSuffix(".dm") ?? name);
}

// Print diagnostics and return whether there were no errors.
function report(compiler: &mut Compiler): bool {
    if (compiler.sources.errors == 0) { compiler.lint(); }
    let warnings: u32 = 0;
    for (const item of &compiler.sources.diagnostics) {
        if (item.severity == Severity.Warning) { warnings += 1; }
        printError(compiler.sources.render(item).trimEnd());
    }
    const errors = compiler.sources.errors;
    if (warnings > 0) { printError(`${warnings} ${warnings == 1 ? "warning" : "warnings"}`); }
    if (errors > 0) { printError(`${errors} ${errors == 1 ? "error" : "errors"}`); }
    return errors == 0;
}

// Translate a program, reporting diagnostics. Returns null on errors.
function translate(home: str, input: str, graph: &Graph, entry: Entry, debug: bool): String | null {
    let compiler = Compiler.new(`${home}/std`);
    compiler.packages = graph.clone();
    const text = compiler.load(input) ? compiler.translate(entry, debug) : null;
    const _ = report(&mut compiler);
    return text;
}

// The system a program is built for.
function targetSystem(options: &Options): System {
    const target = options.target.asStr();
    if (target.length == 0) { return system(); }
    if (target.contains("windows") || target.contains("mingw")) { return System.Windows; }
    if (target.contains("darwin") || target.contains("macos")) { return System.MacOs; }
    if (target.contains("wasi")) { return System.Wasi; }
    return target.contains("linux") ? System.Linux : System.Other;
}

function outputPath(options: &Options): String {
    if (options.output.length > 0) { return options.output.clone(); }
    const inPackage = options.graph.packages.length > 0 && options.paths.length == 0;
    const name = inPackage ? options.graph.packages[0].name.clone() : stem(&options.input);
    const target = options.target.asStr();
    const os = targetSystem(options);
    const file = match (options.emit.asStr()) {
        "c" => `${name}.c`,
        "header" => `${name}.h`,
        "obj" => `${name}.o`,
        "lib" => `lib${name}.a`,
        "shared" => os == System.Windows ? `${name}.dll` : os == System.MacOs ? `lib${name}.dylib` : `lib${name}.so`,
        _ => os == System.Windows ? `${name}.exe` : target.contains("wasm") ? `${name}.wasm` : name.clone(),
    };
    if (!inPackage) { return file; }
    // Packages are built inside their target directory.
    const profile = options.release ? "release" : "debug";
    const directory = target.length == 0 ? String.new() : `${target}/`;
    const path = `${options.graph.packages[0].root}/target/${directory}${profile}`;
    const _ = createDirectories(&path);
    return `${path}/${file}`;
}

function runCommand(command: &Command, what: str): bool {
    return match (command.run()) {
        Ok(status) => status == 0,
        Err(error) => {
            printError(`error: cannot run ${what}: ${error}`);
            false
        },
    };
}

// Start a command line from space-separated words.
function splitCommand(text: str): Command {
    const words = text.split(" ").collect();
    let command = Command.new(words[0]);
    for (const word of words[1..]) { if (word.length > 0) { command.arg(*word); } }
    return command;
}

function compilerCommand(options: &Options): Command {
    let command = splitCommand(&options.cc);
    if (options.target.length > 0) { command.arg(`--target=${options.target}`); }
    if (options.freestanding) {
        // Loops must not become calls to the functions they implement.
        for (const flag of ["-ffreestanding", "-fno-builtin", "-DDOOM_FREESTANDING"]) { command.arg(*flag); }
    }
    return command;
}

function programCommand(options: &Options, program: str): Command {
    if (options.runner.length == 0) { return Command.new(program); }
    let command = splitCommand(&options.runner);
    command.arg(program);
    return command;
}

// Compile generated C into the requested artifact.
function compileC(options: &Options, home: str, source: str, output: str): bool {
    let command = compilerCommand(options);
    for (const flag of ["-std=gnu11", "-w", "-fno-strict-aliasing", "-fwrapv"]) { command.arg(*flag); }
    command.arg(`-I${home}/runtime`);
    if (options.release) {
        command.arg("-O2");
    } else {
        command.arg("-O0");
        command.arg("-g");
        command.arg("-gno-column-info");
    }
    for (const flag of &options.flags) { command.arg(flag); }
    const object = options.emit == "obj" || options.emit == "lib";
    if (object) { command.arg("-c"); }
    if (options.emit == "shared") {
        command.arg("-shared");
        command.arg("-fPIC");
    }
    command.arg("-o");
    const target = options.emit == "lib" ? `${output}.o` : String.from(output);
    command.arg(&target);
    command.arg(source);
    if (!object) {
        command.arg(options.freestanding ? `${home}/runtime/doom_rt_bare.c` : `${home}/runtime/doom_rt.c`);
        for (const item of &options.native) { command.arg(item); }
        for (const item of &options.links) { command.arg(item); }
        // Windows and WebAssembly reserve small stacks unless told otherwise.
        const flags: []str = options.freestanding ? ["-nostdlib"] : match (targetSystem(options)) {
            Windows => ["-lws2_32", "-lbcrypt", "-ladvapi32", "-Wl,--stack,8388608"],
            Wasi => ["-Wl,-z,stack-size=8388608"],
            _ => ["-lm", "-pthread"],
        };
        for (const flag of flags) { command.arg(*flag); }
    }
    if (!runCommand(&command, &options.cc)) {
        printError("error: the C compiler failed");
        return false;
    }
    if (options.emit != "lib") { return true; }
    // A static library also carries the runtime and the C parts of packages.
    let archive = Command.new(environment("DOOM_AR") ?? String.from("ar"));
    archive.arg("rcs");
    archive.arg(output);
    archive.arg(&target);
    const runtime = `${home}/runtime/${options.freestanding ? "doom_rt_bare.c" : "doom_rt.c"}`;
    let objects = Vector<String>.new();
    let ok = true;
    for (const i of 0..options.native.length + 1) {
        let compile = compilerCommand(options);
        for (const flag of ["-std=gnu11", "-O2", "-c", "-o"]) { compile.arg(*flag); }
        const object = `${output}.${i}.o`;
        compile.arg(&object);
        compile.arg(i == 0 ? runtime.clone() : options.native[i - 1].clone());
        ok = ok && runCommand(&compile, &options.cc);
        archive.arg(&object);
        objects.push(object);
    }
    ok = ok && runCommand(&archive, "ar");
    objects.push(target.clone());
    for (const item of &objects) { const _ = removeFile(item); }
    return ok;
}

function temporaryDirectory(): String {
    const base = environment("TMPDIR") ?? environment("TEMP") ?? String.from("/tmp");
    return `${base.stripSuffix("/") ?? base.asStr()}/doom-${id()}`;
}

function build(options: &Options, home: str, entry: Entry, output: str): bool {
    const debug = !options.release && options.emit != "c";
    const text = translate(home, &options.input, &options.graph, entry, debug);
    if (text == null) { return false; }
    const directory = temporaryDirectory();
    const source = options.emit == "c" ? String.from(output) : `${directory}/${stem(&options.input)}.c`;
    if (options.emit != "c") { const _ = createDirectories(&directory); }
    const written = writeText(&source, &text!);
    if (written.isErr()) {
        printError(`error: cannot write '${source}'`);
        return false;
    }
    if (options.emit == "c") { return true; }
    const ok = compileC(options, home, &source, output);
    const _ = removeTree(&directory);
    return ok;
}

function writeHeader(options: &Options, home: str): bool {
    let compiler = Compiler.new(`${home}/std`);
    compiler.packages = options.graph.clone();
    const text = compiler.load(&options.input) ? compiler.describeLibrary() : null;
    if (!report(&mut compiler) || text == null) { return false; }
    const output = outputPath(options);
    if (writeText(&output, &text!).isErr()) {
        printError(`error: cannot write '${output}'`);
        return false;
    }
    return true;
}

function run(options: &Options, home: str): i32 {
    const directory = `${temporaryDirectory()}-run`;
    const _ = createDirectories(&directory);
    const program = `${directory}/${stem(&options.input)}`;
    let status: i32 = 1;
    if (build(options, home, Entry.Main, &program)) {
        let command = programCommand(options, &program);
        for (const item of &options.rest) { command.arg(item); }
        status = match (command.run()) {
            Ok(status) => status,
            Err(error) => {
                printError(`error: cannot run the program: ${error}`);
                1
            },
        };
    }
    const _ = removeTree(&directory);
    return status;
}

// List the source files below a path, or only those with tests.
function collectSources(path: str, tests: bool, out: &mut Vector<String>): void {
    if (!isDirectory(path)) {
        out.push(String.from(path));
        return;
    }
    let names = readDirectory(path).ok() ?? Vector<String>.new();
    names.sort();
    for (const name of &names) {
        const child = `${path}/${name}`;
        if (isDirectory(&child)) {
            if (!name.startsWith(".") && name != "target" && name != "build") { collectSources(&child, tests, out); }
        } else if (name.endsWith(".dm")) {
            if (!tests) {
                out.push(child);
                continue;
            }
            const text = readText(&child).ok();
            if (text != null && (text!.startsWith("test \"") || text!.contains("\ntest \""))) { out.push(child); }
        }
    }
}

// Run one test program. A test that stops it does not stop the others.
function testFile(options: &Options, home: str, path: str): (u32, u32) {
    let own = Options {
        command: options.command.clone(),
        input: String.from(path),
        output: String.new(),
        emit: String.from("exe"),
        target: options.target.clone(),
        cc: options.cc.clone(),
        runner: options.runner.clone(),
        flags: Vector.new(),
        links: Vector.new(),
        rest: Vector.new(),
        paths: Vector.new(),
        release: options.release,
        checkOnly: false,
        locked: false,
        freestanding: false,
        library: false,
        origin: Map.new(),
        native: Vector.new(),
        graph: Graph.new(),
    };
    for (const flag of &options.flags) { own.flags.push(flag.clone()); }
    for (const item of &options.links) { own.links.push(item.clone()); }
    for (const item of &options.native) { own.native.push(item.clone()); }
    own.graph = options.graph.clone();
    const directory = `${temporaryDirectory()}-test`;
    const _ = createDirectories(&directory);
    const program = `${directory}/test`;
    let passed: u32 = 0;
    let failed: u32 = 0;
    println(path);
    if (!build(&own, home, Entry.Tests, &program)) {
        failed = 1;
    } else {
        let start: usize = 0;
        while (true) {
            const progress = `${directory}/progress-${start}`;
            let command = programCommand(options, &program);
            command.arg(`${start}`);
            command.arg(&progress);
            const status = command.run().ok() ?? 1;
            const count = (readBytes(&progress).ok() ?? Vector<u8>.new()).length;
            passed += count as u32;
            if (status == 0) { break; }
            println("FAILED");
            failed += 1;
            start += count + 1;
        }
    }
    const _ = removeTree(&directory);
    return (passed, failed);
}

function test(options: &Options, home: str): i32 {
    let files = Vector<String>.new();
    for (const path of &options.paths) { collectSources(path, true, &mut files); }
    if (options.paths.length == 0) {
        const root = options.graph.packages.length > 0 ? options.graph.packages[0].root.asStr() : ".";
        collectSources(root, true, &mut files);
    }
    let passed: u32 = 0;
    let failed: u32 = 0;
    for (const path of &files) {
        const (good, bad) = testFile(options, home, path);
        passed += good;
        failed += bad;
    }
    println(`${passed} passed, ${failed} failed`);
    return failed == 0 ? 0 : 1;
}

function readStandardInput(): Result<String, IoError> {
    const bytes = readInput()?;
    const text = String.fromUtf8(&bytes);
    return text == null ? Err(IoError.InvalidData) : Ok(text!);
}

// Format files in place, or standard input to standard output.
function formatFiles(options: &Options): i32 {
    let files = Vector<String>.new();
    for (const path of &options.paths) { collectSources(path, false, &mut files); }
    if (options.paths.length == 0) { collectSources(".", false, &mut files); }
    let status: i32 = 0;
    for (const path of &files) {
        const input = path == "-" ? readStandardInput() : readText(path);
        const text = match (input) {
            Ok(text) => text,
            Err(error) => {
                printError(`error: cannot read '${path}': ${error}`);
                status = 1;
                continue;
            },
        };
        let sources = Sources.new();
        const result = format(&mut sources, path, &text);
        if (result == null) {
            for (const item of &sources.diagnostics) { printError(sources.render(item).trimEnd()); }
            status = 1;
            continue;
        }
        if (path == "-") {
            print(result!);
        } else if (result! != text) {
            println(path);
            if (options.checkOnly) {
                status = 1;
            } else if (writeText(path, &result!).isErr()) {
                printError(`error: cannot write '${path}'`);
                status = 1;
            }
        }
    }
    return status;
}

function finish(result: Result<void, String>): i32 {
    return match (result) {
        Ok(_) => 0,
        Err(message) => {
            printError(`error: ${message}`);
            1
        },
    };
}

function currentRoot(): Result<String, String> {
    return packages.findRoot(".").okOr(String.from("there is no doom.toml here, create a package with 'doom init'"));
}

function managePackage(options: &Options): Result<void, String> {
    const command = options.command.asStr();
    if (command == "init") {
        const directory = options.input.length == 0 ? "." : options.input.asStr();
        createDirectories(directory).mapErr((error) => `cannot create '${directory}': ${error}`)?;
        const full = canonicalPath(directory).mapErr((error) => `cannot open '${directory}': ${error}`)?;
        const name = fileName(&full).toLowerAscii();
        packages.create(directory, &name, options.library)?;
        println(`created package '${name}'`);
        return Ok();
    }
    const root = currentRoot()?;
    if (command == "add" || command == "remove") {
        if (options.paths.length != 1 || !packages.isPackageName(&options.input)) {
            return Err(`'doom ${command}' needs the name of one package`);
        }
        let entry = String.new();
        if (command == "add") {
            let fields = Vector<String>.new();
            for (const (key, value) of &options.origin) {
                // Paths are given from here and stored from the manifest.
                let text = value.clone();
                if (key == "path") {
                    const full = canonicalPath(value).mapErr((error) => `cannot open '${value}': ${error}`)?;
                    text = relative(&root, &full);
                }
                let quoted = String.new();
                writeJsonText(&text, &mut quoted);
                fields.push(`${key} = ${quoted}`);
            }
            if (fields.length == 0) { fields.push(String.from("version = \"*\"")); }
            entry = `${options.input} = { ${fields.join(", ")} }`;
        }
        return packages.editDependency(&root, &options.input, &entry);
    }
    if (command == "publish") {
        const target = packages.publish(&packages.resolve(&root, false, options.locked)?)?;
        println(`published ${target}`);
        return Ok();
    }
    const graph = packages.resolve(&root, command == "update", options.locked)?;
    if (command == "tree") { printTree(&graph, 0, 0); }
    return Ok();
}

function printTree(graph: &Graph, index: u32, depth: usize): void {
    const package = &graph.packages[index];
    const version = package.version == null ? String.new() : ` ${package.version!}`;
    println(`${"  ".repeat(depth)}${package.name}${version}`);
    for (const item of &package.aliases) { printTree(graph, item.package, depth + 1); }
}

// Find the package around the input and use its settings.
function openPackage(options: &mut Options): Result<void, String> {
    const start = options.input.length == 0 ? String.from(".") : options.input.clone();
    const root = packages.findRoot(&start);
    if (root == null) {
        if (options.input.length == 0 && options.command != "test") {
            return Err(`'doom ${options.command}' needs a source file or a package with a doom.toml`);
        }
        return Ok();
    }
    options.graph = packages.resolve(&root!, false, options.locked)?;
    for (const package of &options.graph.packages) {
        for (const flag of &package.flags) { options.flags.push(flag.clone()); }
        for (const item of &package.native) { options.native.push(`${package.root}/${item}`); }
        for (const item of &package.links) {
            options.links.push(item.startsWith("-") ? item.clone() : `${package.root}/${item}`);
        }
    }
    if (options.input.length > 0 || options.command == "test") { return Ok(); }
    const package = &options.graph.packages[0];
    const program = `${package.root}/${package.main}`;
    const library = `${package.root}/${package.library}`;
    if (exists(&program)) {
        options.input = program;
    } else if (exists(&library)) {
        if (options.command == "run") { return Err(`'${package.name}' is a library, it has no '${package.main}'`); }
        if (options.emit == "exe") { options.emit = String.from("lib"); }
        options.input = library;
    } else {
        return Err(`package '${package.name}' has neither '${package.main}' nor '${package.library}'`);
    }
    return Ok();
}

function main(): i32 {
    const parsed = parseOptions(&args());
    let options = match (parsed) {
        Ok(options) => options,
        Err(message) => {
            printError(`error: ${message}`);
            return 2;
        },
    };
    const command = options.command.clone();
    if (command == "version" || command == "--version") {
        println(`doom ${VERSION}`);
        return 0;
    }
    if (command == "help" || command == "--help" || command == "-h") {
        print(usage());
        return 0;
    }
    if (command == "fmt") { return formatFiles(&options); }
    if (["init", "add", "remove", "update", "tree", "publish"].contains(&command.asStr())) {
        return finish(managePackage(&options));
    }
    if (command == "lsp") {
        return match (findHome()) {
            Ok(home) => server.serve(&home),
            Err(message) => finish(Err(message)),
        };
    }
    if (!["check", "build", "run", "test"].contains(&command.asStr())) {
        printError(`error: unknown command '${command}', see 'doom help'`);
        return 2;
    }
    const ready = openPackage(&mut options);
    if (ready.isErr()) { return finish(ready); }
    const home = match (findHome()) {
        Ok(home) => home,
        Err(message) => {
            printError(`error: ${message}`);
            return 1;
        },
    };
    if (command == "check") {
        let compiler = Compiler.new(`${home}/std`);
        compiler.packages = options.graph.clone();
        const ok = compiler.load(&options.input) && compiler.translate(Entry.Library, false) != null;
        return report(&mut compiler) && ok ? 0 : 1;
    }
    if (command == "run") { return run(&options, &home); }
    if (command == "test") { return test(&options, &home); }
    const kinds = ["exe", "obj", "lib", "shared", "c", "header"];
    if (!kinds.contains(&options.emit.asStr())) {
        printError(`error: unknown output kind '${options.emit}'`);
        return 2;
    }
    if (options.emit == "header") { return writeHeader(&options, &home) ? 0 : 1; }
    const isLibrary = options.freestanding || options.emit == "obj" || options.emit == "lib" || options.emit == "shared";
    const output = outputPath(&options);
    return build(&options, &home, isLibrary ? Entry.Library : Entry.Main, &output) ? 0 : 1;
}
