// The `doom` command.
import { Compiler } from "./compiler.dm";
import * as driver from "./driver.dm";
import { document } from "./document.dm";
import { Entry } from "./driver.dm";
import { format } from "./format.dm";
import { Options, parseOptions } from "./options.dm";
import * as lint from "./lint.dm";
import * as packages from "./package.dm";
import { Graph } from "./package.dm";
import { Timings } from "./timings.dm";
import { Reuse } from "./reuse.dm";
import * as server from "./server.dm";
import { Severity, Sources } from "./source.dm";
import { compileC, headerReader, programCommand, stem, targetSystem, temporaryDirectory } from "./toolchain.dm";
import { printError, readInput } from "std/io";
import { args, Child, Command, environment, executablePath, Stream } from "std/process";
import { Deque } from "std/deque";
import { processorCount } from "std/thread";
import { writeJsonText } from "std/json";
import { IoError, System } from "std/os";
import { fileName, relative } from "std/path";
import { canonicalPath, createDirectories, exists, isDirectory, readBytes, readDirectory, readText, removeTree, rename, writeText } from "std/fs";

export const VERSION = "0.3.0";

function usage(): String {
    return `usage: doom <command> [options]

commands:
  check [FILE]          report errors without building
  build [FILE]          build a program or library
  run [FILE] [ARGS]     build and run a program
  test [FILE | DIR]...  run the tests in files or directories
  fmt [FILE | DIR]      format source files, or report them with --check
  doc [FILE | DIR]...   describe exported declarations in Markdown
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
  --jobs COUNT          run at most COUNT C compilers at the same time
  --timings             report how long each step takes
  --locked              fail instead of changing doom.lock
`;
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
function prepare(options: &Options, home: str): Compiler {
    let compiler = Compiler.new(`${home}/std`);
    compiler.packages = options.graph.clone();
    compiler.headers = headerReader(options);
    compiler.timings = Timings.new(options.timings);
    return compiler;
}

function translate(options: &Options, home: str, entry: Entry, reuse: &mut Reuse): Vector<String> | null {
    let compiler = prepare(options, home);
    const debug = !options.release && options.emit != "c";
    // Optimization works best on a whole program.
    const split = debug && (options.emit == "exe" || options.emit == "shared");
    const units = compiler.load(&options.input) ? compiler.translate(entry, debug, split) : null;
    const _ = report(&mut compiler);
    // Warnings must appear again, and headers depend on other files.
    if (!compiler.sources.diagnostics.isEmpty() || compiler.modules.iterate().some((item) => item.path.endsWith(".h"))) {
        reuse.base.clear();
    }
    for (const module of &compiler.modules) { reuse.add(&module.path); }
    return units;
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

function build(options: &Options, home: str, entry: Entry, output: str): bool {
    let reuse = Reuse.new(options, home, entry, output);
    if (reuse.isCurrent(output)) { return true; }
    return buildAnew(options, home, entry, output, &mut reuse);
}

// Build a program for a single use, and return its path. It lies in the cache
// or, when it cannot be reused, in a directory of its own.
function buildOnce(options: &Options, home: str, entry: Entry, directory: str): String | null {
    let reuse = Reuse.new(options, home, entry, "");
    const suffix = targetSystem(options) == System.Windows ? ".exe" : "";
    const cached = `${reuse.base}${suffix}`;
    if (reuse.isCurrent(&cached)) { return cached; }
    const _ = createDirectories(directory);
    const program = `${directory}/${stem(&options.input)}${suffix}`;
    if (!buildAnew(options, home, entry, &program, &mut reuse)) { return null; }
    // Other processes can run the old program at this moment.
    if (reuse.base.isEmpty() || rename(&program, &cached).isErr()) { return program; }
    reuse.store(&cached);
    return cached;
}

function buildAnew(options: &Options, home: str, entry: Entry, output: str, reuse: &mut Reuse): bool {
    const units = translate(options, home, entry, reuse);
    if (units == null) { return false; }
    if (options.emit == "c") {
        const written = writeText(output, &units![0]);
        if (written.isErr()) { printError(`error: cannot write '${output}'`); }
        return written.isOk();
    }
    const directory = temporaryDirectory();
    const _ = createDirectories(&directory);
    const result = compileC(options, home, &units!, &directory, output);
    const _ = removeTree(&directory);
    if (result.isErr()) { return finish(result) == 0; }
    reuse.store(output);
    return true;
}

function writeHeader(options: &Options, home: str): bool {
    let compiler = prepare(options, home);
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
    const program = buildOnce(options, home, Entry.Main, &directory);
    let status: i32 = 1;
    if (program != null) {
        let command = programCommand(options, &program!);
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
        jobs: options.jobs,
        freestanding: false,
        library: false,
        timings: options.timings,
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
    const program = buildOnce(&own, home, Entry.Tests, &directory);
    let passed: u32 = 0;
    let failed: u32 = 0;
    println(path);
    if (program == null) {
        failed = 1;
    } else {
        let start: usize = 0;
        while (true) {
            const progress = `${directory}/progress-${start}`;
            let command = programCommand(options, &program!);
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

// Test each file in a process of its own and show the output in order.
function testTogether(options: &Options, files: []String, jobs: usize): (u32, u32) {
    const program = executablePath().ok() ?? String.from("doom");
    const arguments = args();
    let running = Deque<Child>.new();
    let next: usize = 0;
    let passed: u32 = 0;
    let failed: u32 = 0;
    while (next < files.length || running.length > 0) {
        if (next < files.length && running.length < jobs) {
            let command = Command.new(&program);
            command.arg("test");
            command.arg(&files[next]);
            // Pass every option on, but not the paths.
            for (const argument of &arguments[1..]) {
                if (!options.paths.contains(argument)) { command.arg(argument); }
            }
            command.arg("--jobs");
            command.arg("1");
            command.stdout(Stream.Pipe);
            match (command.spawn()) {
                Ok(child) => running.pushBack(child),
                Err(error) => {
                    printError(`error: cannot start '${program}': ${error}`);
                    return (passed, failed + 1);
                },
            }
            next += 1;
            continue;
        }
        let child = running.popFront()!;
        let bytes = Vector<u8>.new();
        while ((child.read(65536, &mut bytes).ok() ?? 0) > 0) {}
        const status = child.wait().ok() ?? 1;
        const text = String.fromUtf8(&bytes) ?? String.new();
        // The last line is "N passed, M failed".
        const body = text.trimEnd();
        const start = body.lastIndexOf("\n");
        const counts = body[(start == null ? 0 : start! + 1)..].split(" ").collect();
        if (start == null || counts.length != 4) {
            print(&text);
            failed += 1;
            continue;
        }
        println(body[..start!]);
        passed += (counts[0].parseU64() ?? 0) as u32;
        const bad = (counts[2].parseU64() ?? 0) as u32;
        failed += bad == 0 && status != 0 ? 1 : bad;
    }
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
    const jobs = options.jobs == 0 ? processorCount() : options.jobs;
    if (files.length > 1 && jobs > 1) {
        const (good, bad) = testTogether(options, &files, jobs);
        passed = good;
        failed = bad;
        files.clear();
    }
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

// Write one page for all files.
function describeFiles(options: &Options): i32 {
    let out = String.new();
    let paths = options.paths.clone();
    if (paths.isEmpty()) { paths.push(String.from(".")); }
    for (const root of &paths) {
        let files = Vector<String>.new();
        collectSources(root, false, &mut files);
        for (const path of &files) {
            const text = match (readText(path)) {
                Ok(text) => text,
                Err(error) => {
                    printError(`error: cannot read '${path}': ${error}`);
                    return 1;
                },
            };
            // Names are relative to the parent of the directory, as in imports.
            const parent = root.trimEnd().lastIndexOf("/");
            const short = parent == null || !isDirectory(root) ? path.asStr() : path[parent! + 1..];
            const page = document(short.stripSuffix(".dm") ?? short, path, &text);
            if (page == null) {
                printError(`error: '${path}' has syntax errors, see 'doom check'`);
                return 1;
            }
            out.push(&page!);
        }
    }
    if (options.output.isEmpty()) {
        print(&out);
    } else if (writeText(&options.output, &out).isErr()) {
        printError(`error: cannot write '${options.output}'`);
        return 1;
    }
    return 0;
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
    if (command == "doc") { return describeFiles(&options); }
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
        let compiler = prepare(&options, &home);
        const ok = compiler.load(&options.input) && compiler.translate(Entry.Library, false, false) != null;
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
