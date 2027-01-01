// The `doom` command.
import { START, startProgram } from "./start.dm";
import * as commands from "./commands.dm";
import { placeFrom } from "./paths.dm";
import { document } from "./document.dm";
import { evaluate, open, openToRun, Task } from "./evaluate.dm";
import { Final } from "./snippet.dm";
import { format } from "./format.dm";
import { Library } from "./help.dm";
import * as mcp from "./mcp.dm";
import { Options, parseOptions, VERSION } from "./options.dm";
import * as packages from "./package.dm";
import * as access from "./access.dm";
import * as registry from "./registry.dm";
import { Graph } from "./package.dm";
import * as server from "./server.dm";
import { collectSources, Session } from "./session.dm";
import { Sources } from "./source.dm";
import { clear, counted, enableProgress, isInteractive, printProblem, printSuccess, show, styleOf, Style } from "./terminal.dm";
import { makePrebuilt } from "./linking.dm";
import { targetSystem, temporaryDirectory } from "./toolchain.dm";
import { upgrade } from "./upgrade.dm";
import { commandUsage, unknownCommand, usage } from "./usage.dm";
import { isTerminal, printError, readInput, readLine } from "std/io";
import { Requirement } from "std/semver";
import { args, executablePath } from "std/process";
import { writeJsonText } from "std/json";
import { IoError } from "std/os";
import { fileName, relative } from "std/path";
import { canonicalPath, changeDirectory, createDirectories, exists, isDirectory, readText, removeTree, writeText } from "std/fs";

// Directory that holds `std` and `runtime`.
function findHome(): Result<String, String> {
    const custom = placeFrom("DOOM_HOME");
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
    let changed: usize = 0;
    for (const path of &files) {
        const input = path == "-" ? readStandardInput() : readText(path);
        const text = match (input) {
            Ok(text) => text,
            Err(error) => {
                printProblem(`cannot read '${path}': ${error}`);
                status = 1;
                continue;
            },
        };
        let sources = Sources.new();
        const result = format(&mut sources, path, &text);
        if (result == null) {
            for (const item of &sources.diagnostics) { printError(sources.renderFor(item, styleOf(2), "").trimEnd()); }
            status = 1;
            continue;
        }
        if (path == "-") {
            print(result!);
        } else if (result! != text) {
            println(path);
            changed += 1;
            if (options.checkOnly) {
                status = 1;
            } else if (writeText(path, &result!).isErr()) {
                printProblem(`cannot write '${path}'`);
                status = 1;
            }
        }
    }
    if (options.checkOnly && changed > 0) {
        if (isInteractive(2)) { printProblem(`${counted(changed, "file")} would change, run 'doom fmt'`); }
    } else if (status == 0) {
        const total = counted(files.length, "file");
        printSuccess(changed == 0 ? `${total} already formatted` : `formatted ${changed} of ${total}`);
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
                    printProblem(`cannot read '${path}': ${error}`);
                    return 1;
                },
            };
            // Names are relative to the parent of the directory, as in imports.
            const parent = root.trimEnd().lastIndexOf("/");
            const short = parent == null || !isDirectory(root) ? path.asStr() : path[parent! + 1..];
            const page = document(short.stripSuffix(".dm") ?? short, path, &text);
            if (page == null) {
                printProblem(`'${path}' has syntax errors, see 'doom check'`);
                return 1;
            }
            out.push(&page!);
        }
    }
    if (options.output.isEmpty()) {
        print(&out);
    } else if (writeText(&options.output, &out).isErr()) {
        printProblem(`cannot write '${options.output}'`);
        return 1;
    }
    return 0;
}

function finish(result: Result<void, String>): i32 {
    return match (result) {
        Ok(_) => 0,
        Err(message) => {
            printProblem(`${message}`);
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

function logIn(url: String, isPasted: bool): Result<String, String> {
    let secret = String.new();
    // Scripts write the token into the command.
    if (isPasted || !isTerminal(0)) { secret = readToken()?; }
    if (secret.isEmpty() && !isPasted) {
        const given = access.askWebsite(&url)?;
        if (given == null) { printError("This registry only knows access tokens."); }
        secret = given ?? readToken()?;
    }
    return access.login(&url, &secret);
}

function readToken(): Result<String, String> {
    if (isTerminal(0)) {
        const page = access.tokenPage(&access.address());
        printError(page == null ? String.from("Paste an access token:") : `Create a token at ${page!} and paste it here:`);
    }
    const line = readLine().mapErr((error) => `cannot read the token: ${error}`)? ?? String.new();
    return Ok(line.trim().toString());
}

function managePackage(options: &Options): Result<void, String> {
    const command = options.command.asStr();
    const mark = isInteractive(1) ? `${styleOf(1).good()} ` : String.new();
    if (command == "init" || command == "new") {
        if (command == "new" && options.input.isEmpty()) { return Err(String.from("'doom new' needs the name of a directory")); }
        const directory = options.input.length == 0 ? "." : options.input.asStr();
        createDirectories(directory).mapErr((error) => `cannot create '${directory}': ${error}`)?;
        const full = canonicalPath(directory).mapErr((error) => `cannot open '${directory}': ${error}`)?;
        const name = fileName(&full).toLowerAscii();
        packages.create(directory, &name, options.library)?;
        println(`${mark}created package '${name}'`);
        if (isInteractive(1)) {
            const style = styleOf(1);
            println(style.dim("\nNext:"));
            if (directory != ".") { println(`  cd ${directory}`); }
            println(options.library ? "  doom test" : "  doom run");
        }
        return Ok();
    }
    if (command == "search") {
        show("searching the registry");
        const found = registry.search(options.paths.join(" "))?;
        clear();
        if (found.isEmpty()) { println("no packages found"); }
        print(&found);
        return Ok();
    }
    if (command == "login") {
        println(`${mark}${logIn(options.input.isEmpty() ? access.address() : options.input.clone(), options.pasted)?}`);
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
                const wanted = Requirement.parse(version) == null ? registry.requirementFor(name, version)? : version.toString();
                entry = `${name} = "${wanted}"`;
            }
        }
        packages.editDependency(&root, name, &entry)?;
        clear();
        println(entry.isEmpty() ? `${mark}removed '${name}'` : `${mark}added ${entry}${name == "std" ? "" : `, import it from "pkg/${name}"`}`);
        return Ok();
    }
    if (command == "pack") {
        println(`${mark}${registry.writeArchive(&packages.resolve(&root, false, options.locked)?, &options.output)?}`);
        return Ok();
    }
    if (command == "publish") {
        show(options.checkOnly ? "checking the package" : "publishing");
        const answer = registry.publish(&packages.resolve(&root, false, options.locked)?, options.checkOnly)?;
        clear();
        println(`${mark}${answer}`);
        return Ok();
    }
    const graph = packages.resolve(&root, command == "update", options.locked)?;
    clear();
    if (command == "tree") { printTree(&graph, 0, "", ""); }
    if (command == "update") { printSuccess(`doom.lock is up to date, ${counted(graph.packages.length - 1, "dependency").replace("ys", "ies")}`); }
    return Ok();
}

// `first` leads the line of a package, and `rest` those of its dependencies.
function printTree(graph: &Graph, index: u32, first: str, rest: str): void {
    const style = styleOf(1);
    const package = &graph.packages[index];
    const version = package.version == null ? String.new() : ` ${style.dim(package.version!.toString())}`;
    println(`${style.dim(first)}${package.name}${version}`);
    for (const i of 0..package.aliases.length) {
        const isLast = i + 1 == package.aliases.length;
        const next = isInteractive(1) ? (isLast ? ("└── ", "    ") : ("├── ", "│   ")) : ("  ", "  ");
        printTree(graph, package.aliases[i].package, `${rest}${next.0}`, `${rest}${next.1}`);
    }
}

// Find the package around the input and use its settings, including the
// standard library that it asks for.
function openPackage(options: &mut Options, home: &mut String): Result<void, String> {
    // These find their files themselves.
    const findsFiles = options.command == "test" || options.command == "bench";
    const start = options.input.length == 0 ? String.from(".") : options.input.clone();
    const root = packages.findRoot(&start);
    if (root == null) {
        if (options.input.length == 0 && !findsFiles) {
            return Err(`'doom ${options.command}' needs a source file or a package with a doom.toml`);
        }
        return Ok();
    }
    options.graph = packages.resolve(&root!, false, options.locked)?;
    const own = options.graph.home()?;
    if (own != null) { *home = own!; }
    const target = targetSystem(options);
    // Output of `doom run` would be lost without one.
    options.console = options.graph.packages[0].console || options.command != "build";
    for (const package of &options.graph.packages) {
        const inputs = package.inputsFor(target);
        options.flags.append(&inputs.flags);
        for (const item of &inputs.native) { options.native.push(`${package.root}/${item}`); }
        for (const item of &inputs.links) {
            options.links.push(item.startsWith("-") ? item.clone() : `${package.root}/${item}`);
        }
    }
    if (options.input.length > 0 || findsFiles) { return Ok(); }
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

// Go to the files of a package from the registry, to install its program.
function enterPublished(options: &mut Options): Result<void, String> {
    const (name, version) = divided(&options.input);
    if (!packages.isPackageName(name)) { return Err(`there is no file '${options.input}', and it is no name of a package`); }
    const root = registry.checkOut(name, version)?;
    changeDirectory(&root).mapErr((error) => `cannot open '${root}': ${error}`)?;
    if (!exists("src/main.dm") && !(readText("doom.toml").ok() ?? String.new()).contains("\nmain =")) {
        return Err(`'${name}' is a library, use 'doom add ${name}' in your package`);
    }
    options.input = String.new();
    options.paths = Vector.new();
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

// Makes the runtime ready for computers without a C compiler. Releases do it.
const PREPARE: str = "@prepare";

function prepare(): i32 {
    const directory = temporaryDirectory();
    const result = createDirectories(&directory).mapErr((_) => `cannot create '${directory}'`)
        .andThen(() => findHome())
        .andThen((home) => parseOptions(&["run".toString(), "runtime.dm".toString()]).andThen((options) => makePrebuilt(&options, &home, &directory)));
    const _ = removeTree(&directory);
    if (result.isErr()) { printProblem(&result.err()!); return 1; }
    return 0;
}

function main(): i32 {
    if (args().get(0).isSome() && args()[0] == START) { startProgram(&args()); }
    if (args().get(0).isSome() && args()[0] == PREPARE) { return prepare(); }
    let options = match (parseOptions(&args())) {
        Ok(options) => options,
        Err(message) => {
            printProblem(`${message}`);
            return 2;
        },
    };
    const command = options.command.clone();
    const isServer = command == "lsp" || command == "mcp" || command == "watch";
    if (!options.json && !options.timings && !isServer) { enableProgress(); }
    match (command.asStr()) {
        "version" | "--version" => {
            println(`${styleOf(1).bold("doom")} ${VERSION}`);
            return 0;
        },
        "help" | "--help" | "-h" => {
            if (options.input.isEmpty()) {
                print(usage(styleOf(1)));
                return 0;
            }
            const text = commandUsage(&options.input, styleOf(1));
            if (text == null) {
                printProblem(&unknownCommand(&options.input));
                return 2;
            }
            print(&text!);
            return 0;
        },
        "fmt" => { return formatFiles(&options); },
        "doc" => { return describeFiles(&options); },
        "init" | "new" | "add" | "remove" | "update" | "tree" | "publish" | "pack" | "search" | "login" | "yank" => { return finish(managePackage(&options)); },
        "completions" => { return finish(commands.completions(&options.input, &usage(Style.plain()))); },
        "upgrade" => { return finish(options.paths.length > 1 ? Err(String.from("'doom upgrade' takes one version")) : upgrade(&options.input, options.checkOnly)); },
        "clean" => { return finish(commands.clean(&options)); },
        "watch" => { return commands.watch(&args()); },
        "check" | "build" | "run" | "test" | "bench" | "eval" | "install" | "fix" | "docs" | "skill" | "doctor" | "lsp" | "mcp" => {},
        _ => {
            printProblem(&unknownCommand(&command));
            return 2;
        },
    }
    let home = match (findHome()) {
        Ok(home) => home,
        Err(message) => {
            printProblem(`${message}`);
            return 1;
        },
    };
    match (command.asStr()) {
        "lsp" => { return server.serve(&home); },
        "mcp" => { return mcp.serve(&options, &home, &usage(Style.plain())); },
        "skill" => { return finish(commands.skill(&options, &home)); },
        "doctor" => { return commands.doctor(&options, &home); },
        "docs" => {
            const query = options.paths.join(" ");
            const found = Library.open(&home, &usage(Style.plain())).find(&query);
            if (found == null) {
                printProblem(`nothing in the documentation mentions '${query}'`);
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
    if (command == "install" && !options.input.isEmpty() && (!exists(&options.input) || isDirectory(&options.input))) {
        const entered = enterPublished(&mut options);
        if (entered.isErr()) { return finish(entered); }
    }
    const ready = openPackage(&mut options, &mut home);
    if (ready.isErr()) { return finish(ready); }
    if (command == "bench") { return commands.bench(options, &home); }
    if (command == "fix") { return finish(commands.fix(options, &home)); }
    if (command == "install") { return finish(commands.install(options, &home)); }
    const kinds = ["exe", "obj", "lib", "shared", "c", "header"];
    if (!kinds.contains(&options.emit.asStr())) {
        printProblem(`unknown output kind '${options.emit}'`);
        return 2;
    }
    return work(options, &home);
}
