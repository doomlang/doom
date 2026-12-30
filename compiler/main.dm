// The `doom` command.
import * as commands from "./commands.dm";
import { document } from "./document.dm";
import { evaluate, open, openToRun, Task } from "./evaluate.dm";
import { Final } from "./snippet.dm";
import { format } from "./format.dm";
import { Library } from "./help.dm";
import * as mcp from "./mcp.dm";
import { Options, parseOptions, VERSION } from "./options.dm";
import * as packages from "./package.dm";
import * as registry from "./registry.dm";
import { Graph } from "./package.dm";
import * as server from "./server.dm";
import { collectSources, Session } from "./session.dm";
import { Sources } from "./source.dm";
import { isTerminal, printError, readInput, readLine } from "std/io";
import { Requirement } from "std/semver";
import { args, environment, executablePath } from "std/process";
import { writeJsonText } from "std/json";
import { IoError } from "std/os";
import { fileName, relative } from "std/path";
import { canonicalPath, createDirectories, exists, isDirectory, readText, writeText } from "std/fs";

function usage(): String {
    return `usage: doom <command> [options]

programs:
  run [FILE] [ARGS]     build and run a program
  build [FILE]          build a program or library
  check [FILE]          report errors without building
  test [FILE | DIR]...  run the tests in files or directories
  bench [FILE | DIR]... run optimized programs, those in bench/ by default
  eval [CODE] [ARGS]    run a piece of code, or standard input
  watch COMMAND [ARGS]  repeat a command whenever a source file changes

source files:
  fmt [FILE | DIR]      format source files, or report them with --check
  fix [FILE]            apply the fixes that the compiler suggests
  doc [FILE | DIR]...   describe exported declarations in Markdown

packages:
  new DIR               create a package, or a library with --lib
  init [DIR]            the same in an existing directory
  add NAME[@RANGE]      add a package of the registry, or from --path DIR or --git URL
  remove NAME           remove a dependency
  update                move locked dependencies to their newest versions
  tree                  show the packages of a program
  search WORDS          find packages in the registry
  publish               put the package into the registry, or test it with --check
  yank NAME@VERSION     keep others from choosing a version, --undo restores it
  login [URL]           remember a registry and a token from standard input
  install [FILE]        build an optimized program and copy it to ~/.local/bin

help and tools:
  docs [QUERY]          read the guide, the library reference, and this help
  mcp                   serve AI agents over the Model Context Protocol
  lsp                   serve editors over standard input and output
  doctor                check the installation
  clean                 delete what builds of the package left, and --all the cache
  completions SHELL     print completions for bash, zsh, or fish
  version               print the version
  help                  print this help

Without FILE, commands use the package around the current directory, which is
described by its doom.toml. The file "-" stands for standard input.

options:
  -o PATH               output path
  --release             optimize
  --json                print results and diagnostics as JSON
  --timeout SECONDS     stop programs after this time when --json is given
  --emit KIND           exe, obj, lib, shared, c, or header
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

// "name@version" in two parts.
function divided(text: str): (str, str) {
    const at = text.indexOf("@");
    return at == null ? (text, "") : (text[..at!], text[at! + 1..]);
}

function managePackage(options: &Options): Result<void, String> {
    const command = options.command.asStr();
    if (command == "init" || command == "new") {
        if (command == "new" && options.input.isEmpty()) { return Err(String.from("'doom new' needs the name of a directory")); }
        const directory = options.input.length == 0 ? "." : options.input.asStr();
        createDirectories(directory).mapErr((error) => `cannot create '${directory}': ${error}`)?;
        const full = canonicalPath(directory).mapErr((error) => `cannot open '${directory}': ${error}`)?;
        const name = fileName(&full).toLowerAscii();
        packages.create(directory, &name, options.library)?;
        println(`created package '${name}'`);
        return Ok();
    }
    if (command == "search") {
        const found = registry.search(options.paths.join(" "))?;
        if (found.isEmpty()) { println("no packages found"); }
        print(&found);
        return Ok();
    }
    if (command == "login") {
        const url = options.input.isEmpty() ? registry.address() : options.input.clone();
        if (isTerminal(0)) {
            const page = registry.tokenPage(&url);
            printError(page == null ? `Token for ${url}:` : `Create a token at ${page!} and paste it here:`);
        }
        const secret = readLine().mapErr((error) => `cannot read the token: ${error}`)? ?? String.new();
        println(registry.login(&url, secret.trim())?);
        return Ok();
    }
    if (command == "yank") {
        const (name, version) = divided(&options.input);
        println(registry.yank(name, version, options.undo)?);
        return Ok();
    }
    const root = currentRoot()?;
    if (command == "add" || command == "remove") {
        const (name, version) = divided(&options.input);
        if (options.paths.length != 1 || !packages.isPackageName(name)) {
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
            entry = `${name} = { ${fields.join(", ")} }`;
            if (fields.isEmpty()) {
                // Everything that is compatible with the newest version.
                const wanted = version.isEmpty() ? `^${registry.pickVersion(name, &Requirement.parse("*")!)?}` : version.toString();
                entry = `${name} = "${wanted}"`;
            }
        }
        packages.editDependency(&root, name, &entry)?;
        println(entry.isEmpty() ? `removed '${name}'` : `added ${entry}`);
        return Ok();
    }
    if (command == "publish") {
        println(registry.publish(&packages.resolve(&root, false, options.locked)?, options.checkOnly)?);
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

// Text of the input when it is not a file.
function givenText(options: &Options): Result<String | null, String> {
    if (options.command == "eval" && !options.input.isEmpty() && options.input != "-") { return Ok(Some(options.input.clone())); }
    if (options.command != "eval" && options.input != "-") { return Ok(null); }
    return readStandardInput().map((text) => Some(text)).mapErr((error) => `cannot read standard input: ${error}`);
}

// Work on a piece of code instead of a file.
function useText(given: Options, home: str, text: String): i32 {
    let options = given;
    options.input = String.from("snippet.dm");
    options.paths = Vector.from([options.input.clone()]);
    const command = options.command.clone();
    const isRun = command == "eval" || command == "run";
    if (options.json) {
        const task = isRun ? Task.Run : command == "test" ? Task.Test : Task.Check;
        const result = evaluate(options, home, task, text, null);
        println(&result);
        return result.get("ok")!.asBool() == true ? 0 : 1;
    }
    let session = isRun ? openToRun(options, home, &text) : open(options, home, &text, Final.Discard);
    session.quiet = false;
    if (isRun) { return session.run(); }
    if (command == "test") { return session.test(); }
    if (command == "build") { return session.build() ? 0 : 1; }
    return session.check() ? 0 : 1;
}

function work(options: Options, home: str): i32 {
    let session = Session.new(options, home);
    if (session.options.command == "test") { return session.test(); }
    if (session.options.command == "run") {
        if (!session.quiet) { return session.run(); }
        const result = session.runQuietly(null, session.options.limit);
        println(&result);
        return result.get("ok")!.asBool() == true ? 0 : 1;
    }
    const isBuild = session.options.command == "build";
    const ok = isBuild ? session.build() : session.check();
    if (session.quiet) { println(commands.outcome(ok, &session.diagnostics)); }
    return ok ? 0 : 1;
}

function main(): i32 {
    let options = match (parseOptions(&args())) {
        Ok(options) => options,
        Err(message) => {
            printError(`error: ${message}`);
            return 2;
        },
    };
    const command = options.command.clone();
    match (command.asStr()) {
        "version" | "--version" => {
            println(`doom ${VERSION}`);
            return 0;
        },
        "help" | "--help" | "-h" => {
            print(usage());
            return 0;
        },
        "fmt" => { return formatFiles(&options); },
        "doc" => { return describeFiles(&options); },
        "init" | "new" | "add" | "remove" | "update" | "tree" | "publish" | "search" | "login" | "yank" => { return finish(managePackage(&options)); },
        "completions" => { return finish(commands.completions(&options.input, &usage())); },
        "clean" => { return finish(commands.clean(&options)); },
        "watch" => { return commands.watch(&args()); },
        "check" | "build" | "run" | "test" | "bench" | "eval" | "install" | "fix" | "docs" | "doctor" | "lsp" | "mcp" => {},
        _ => {
            printError(`error: unknown command '${command}', see 'doom help'`);
            return 2;
        },
    }
    const home = match (findHome()) {
        Ok(home) => home,
        Err(message) => {
            printError(`error: ${message}`);
            return 1;
        },
    };
    match (command.asStr()) {
        "lsp" => { return server.serve(&home); },
        "mcp" => { return mcp.serve(&options, &home, &usage()); },
        "doctor" => { return commands.doctor(&options, &home); },
        "docs" => {
            const query = options.paths.join(" ");
            const found = Library.open(&home, &usage()).find(&query);
            if (found == null) {
                printError(`error: nothing in the documentation mentions '${query}'`);
                return 1;
            }
            print(&found!);
            return 0;
        },
        _ => {},
    }
    const text = match (givenText(&options)) {
        Ok(text) => text,
        Err(message) => { return finish(Err(message)); },
    };
    if (text != null) { return useText(options, &home, text!); }
    if (command == "bench") { return commands.bench(options, &home); }
    const ready = openPackage(&mut options);
    if (ready.isErr()) { return finish(ready); }
    if (command == "fix") { return finish(commands.fix(options, &home)); }
    if (command == "install") { return finish(commands.install(options, &home)); }
    const kinds = ["exe", "obj", "lib", "shared", "c", "header"];
    if (!kinds.contains(&options.emit.asStr())) {
        printError(`error: unknown output kind '${options.emit}'`);
        return 2;
    }
    return work(options, &home);
}
