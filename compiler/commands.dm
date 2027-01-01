// Commands around the compiler: maintenance, watching files, and setup.
import { Options, VERSION } from "./options.dm";
import * as packages from "./package.dm";
import { placeFrom, userDirectory } from "./paths.dm";
import * as access from "./access.dm";
import { startsProgram } from "./project.dm";
import { collectSources, programAround, Session } from "./session.dm";
import { clear, isInteractive, printProblem, shortTime, show, styleOf } from "./terminal.dm";
import { hasPrebuilt } from "./linking.dm";
import { headerReader, stem } from "./toolchain.dm";
import {
    createDirectories, exists, isDirectory, metadata, readText, removeTree, rename, writeAtomic,
} from "std/fs";
import { Json } from "std/json";
import { System, system } from "std/os";
import { Command, environment, executablePath } from "std/process";
import { sleep, DateTime, Duration, Instant } from "std/time";

type Step<T> = Result<T, String>;

export function outcome(ok: bool, diagnostics: &Json): Json {
    let out = Json.object();
    out.set("ok", Json.Bool(ok));
    out.set("diagnostics", diagnostics.clone());
    return out;
}

// Delete the build directory of the package, or everything in the cache that
// can be made again.
export function clean(options: &Options): Step<void> {
    let paths = Vector<String>.new();
    const root = packages.findRoot(".");
    if (root != null) { paths.push(`${root!}/target`); }
    if (options.all) {
        const cache = packages.cacheDirectory()?;
        paths.push(`${cache}/objects`);
        paths.push(`${cache}/programs`);
    }
    if (paths.isEmpty()) { return Err(String.from("there is no doom.toml here, 'doom clean --all' empties the cache")); }
    for (const path of &paths) {
        if (!exists(path)) { continue; }
        removeTree(path).mapErr((error) => `cannot delete '${path}': ${error}`)?;
        println(`${isInteractive(1) ? `${styleOf(1).good()} ` : String.new()}deleted ${path}`);
    }
    return Ok();
}

// Write the skill for AI agents where they look for it. Claude Code has a
// directory of its own, and most others share one.
export function skill(options: &Options, home: str): Step<void> {
    // The repository has it next to `std`, an installation above `lib`.
    const text = [home.toString(), `${home}/../..`].iterate().map((root) => readText(`${*root}/skills/doom/SKILL.md`).ok()).find((text) => text != null) ?? null;
    if (text == null) { return Err(String.from("this installation has no skill, get it from https://github.com/doomlang/doom")); }
    const root = options.global ? userDirectory() : packages.findRoot(".") ?? String.from(".");
    if (root == null) { return Err(String.from("cannot find your home directory, set HOME")); }
    for (const place of [".claude", ".agents"]) {
        const directory = `${root!}/${*place}/skills/doom`;
        createDirectories(&directory).mapErr((error) => `cannot create '${directory}': ${error}`)?;
        const file = `${directory}/SKILL.md`;
        writeAtomic(&file, text!.bytes()).mapErr((error) => `cannot write '${file}': ${error}`)?;
        println(`${isInteractive(1) ? `${styleOf(1).good()} ` : String.new()}wrote ${file}`);
    }
    return Ok();
}

// Everything that decides whether a file changed.
function stamps(files: []String): Vector<(u64, i64)> {
    let out = Vector<(u64, i64)>.new();
    for (const path of files) {
        out.push(match (metadata(path)) { Ok(info) => (info.size, info.modified), Err(_) => (0, 0) });
    }
    return out;
}

// Repeat a command whenever a source file below the current directory changes.
export function watch(arguments: []String): i32 {
    if (arguments.length < 2) {
        printProblem("'doom watch' needs a command, such as 'doom watch test'");
        return 2;
    }
    const program = executablePath().ok() ?? String.from("doom");
    let last: Vector<(u64, i64)> | null = null;
    while (true) {
        let files = Vector<String>.new();
        collectSources(".", false, &mut files);
        if (exists("doom.toml")) { files.push(String.from("doom.toml")); }
        const next = stamps(&files);
        const isSame = match (&last) {
            Some(before) => before.length == next.length && (0..next.length).every((i) => before[i].0 == next[i].0 && before[i].1 == next[i].1),
            None => false,
        };
        if (!isSame) {
            const start = Instant.now();
            let command = Command.new(&program);
            for (const argument of &arguments[1..]) { command.arg(argument); }
            const status = command.run().ok() ?? 1;
            const style = styleOf(1);
            const result = status == 0 ? style.green("ok") : style.red(`failed with status ${status}`);
            println(`${style.dim("---")} ${result} ${style.dim(`after ${shortTime(start.elapsed())}, waiting for changes`)}`);
            last = Some(next);
        }
        sleep(Duration.fromMilliseconds(150));
    }
    return 0;
}

// Apply every fix that comes with an error, until none is left.
export function fix(options: Options, home: str): Step<void> {
    let count: usize = 0;
    // Without the program around it, a part of one shows mistakes in other files that
    // are none.
    const text = readText(&options.input).ok() ?? String.new();
    const isAlone = !startsProgram(&text) && programAround(&options.input) == null;
    for (const _ of 0..20) {
        let session = Session.new(options.clone(), home);
        session.quiet = true;
        const _ = session.check();
        let edits = Map<String, Vector<Json>>.new();
        for (const item of session.diagnostics.asArray()) {
            const change = item.get("fix");
            const file = (item.get("file") ?? &Json.Null).asText();
            if (change == null || file == null) { continue; }
            if (!edits.has(file!)) { edits.set(file!.toString(), Vector.new()); }
            const list = edits.getMut(file!)!;
            if (!list.iterate().some((known) => known == change!)) { list.push(change!.clone()); }
        }
        // Files of the library and of dependencies stay as they are.
        const root = packages.findRoot(&options.input);
        let isChanged = false;
        for (const (file, list) of &edits) {
            if (isAlone && *file != options.input) { continue; }
            if (file.startsWith(home) || root != null && packages.findRoot(file) != root) { continue; }
            const text = readText(file).mapErr((error) => `cannot read '${file}': ${error}`)?;
            const next = applyAll(&text, list);
            if (next == text) { continue; }
            writeAtomic(file, next.bytes()).mapErr((error) => `cannot write '${file}': ${error}`)?;
            count += list.length;
            isChanged = true;
        }
        if (!isChanged) { break; }
    }
    println(`${isInteractive(1) ? `${styleOf(1).good()} ` : String.new()}applied ${count} ${count == 1 ? "fix" : "fixes"}`);
    return Ok();
}

function offsetOf(text: str, change: &Json, line: str, column: str): usize {
    const row = (change.get(line) ?? &Json.Int(1)).asInt() ?? 1;
    const within = (change.get(column) ?? &Json.Int(1)).asInt() ?? 1;
    let at: usize = 0;
    for (const _ of 1..row) { at = (text.indexOfFrom("\n", at) ?? text.length - 1) + 1; }
    return (at + (within - 1) as usize).min(text.length);
}

function applyAll(text: str, changes: &Vector<Json>): String {
    let edits = Vector<(usize, usize, String)>.new();
    for (const change of changes) {
        const start = offsetOf(text, change, "line", "column");
        const end = offsetOf(text, change, "endLine", "endColumn").max(start);
        edits.push((start, end, ((change.get("text") ?? &Json.Null).asText() ?? "").toString()));
    }
    edits.sortBy((a, b) => a.0.compare(&b.0));
    let out = String.new();
    let at: usize = 0;
    for (const edit of &edits) {
        if (edit.0 < at) { continue; }
        out.push(text[at..edit.0]);
        out.push(&edit.2);
        at = edit.1;
    }
    out.push(text[at..]);
    return out;
}

// Build an optimized program and copy it to a directory of programs.
export function install(options: Options, home: str): Step<void> {
    let given = options;
    given.release = true;
    const bin = placeFrom("DOOM_BIN") ?? userDirectory().map((user) => `${user}/.local/bin`);
    if (bin == null) { return Err(String.from("cannot find your home directory, set DOOM_BIN")); }
    const name = given.graph.packages.isEmpty() || !given.paths.isEmpty() ? stem(&given.input) : given.graph.packages[0].name.clone();
    const target = `${bin!}/${name}${system() == System.Windows ? ".exe" : ""}`;
    createDirectories(&bin!).mapErr((error) => `cannot create '${bin!}': ${error}`)?;
    // Replacing the file at once keeps running programs intact.
    given.output = `${target}.new`;
    given.emit = String.from("exe");
    let session = Session.new(given, home);
    if (!session.build()) { return Err(String.from("the program was not installed")); }
    rename(`${target}.new`, &target).mapErr((error) => `cannot write '${target}': ${error}`)?;
    println(`${isInteractive(1) ? `${styleOf(1).good()} ` : String.new()}installed ${target}`);
    const isWindows = system() == System.Windows;
    const known = (environment("PATH") ?? String.new()).split(isWindows ? ";" : ":").some((path) => path.replace("\\", "/") == bin!.replace("\\", "/"));
    if (!known) { println(styleOf(1).dim(`add ${bin!} to PATH to run it as '${name}'`)); }
    return Ok();
}

// Run optimized programs, those in `bench` unless others are given.
export function bench(options: Options, home: str): i32 {
    let files = Vector<String>.new();
    for (const path of &options.paths) { collectSources(path, false, &mut files); }
    if (options.paths.isEmpty() && isDirectory("bench")) { collectSources("bench", false, &mut files); }
    if (files.isEmpty()) {
        printProblem("there are no programs in 'bench'");
        return 1;
    }
    let failed: i32 = 0;
    for (const path of &files) {
        let given = options.clone();
        given.release = true;
        given.input = path.clone();
        if (files.length > 1) { println(styleOf(1).bold(path)); }
        let session = Session.new(given, home);
        if (session.run() != 0) { failed = 1; }
    }
    return failed;
}

// Report the parts of an installation and whether they work.
export function doctor(options: &Options, home: str): i32 {
    let ok = true;
    const style = styleOf(1);
    const line = (name: str, value: str) => { println(`${style.bold(name.padEnd(12))} ${value}`); };
    // Whether a part works, for people.
    const marked = (works: bool, text: str): String => {
        if (!isInteractive(1)) { return String.from(text); }
        return `${works ? style.good() : style.bad()} ${text}`;
    };
    line("version", VERSION);
    line("compiler", &(executablePath().ok() ?? String.new()));
    line("library", home);
    line("cache", &(packages.cacheDirectory().ok() ?? String.from("none, set DOOM_CACHE")));
    line("registry", &access.address());
    let reader = headerReader(options);
    let command = Command.new(&reader.command[0]);
    for (const part of &reader.command[1..]) { command.arg(part); }
    command.arg("--version");
    const about = command.output().ok();
    const hasCompiler = about != null && about!.status == 0;
    if (!hasCompiler) {
        ok = hasPrebuilt(home);
        const need = ok ? "needed for C code, other systems, and the fastest programs" : "install clang or choose another with --cc or DOOM_CC";
        line("C compiler", marked(ok, `'${options.cc}' does not work, ${need}`));
    } else {
        const text = String.fromUtf8Lossy(&about!.stdout);
        line("C compiler", marked(true, text.lines().next() ?? ""));
    }
    let git = Command.new("git");
    git.arg("--version");
    const version = git.output().ok();
    const found = version == null ? String.from("missing, needed for dependencies from git") : String.fromUtf8Lossy(&version!.stdout).trim().toString();
    line("git", marked(version != null, &found));
    show("building a program");
    let session = Session.new(options.clone(), home);
    session.options.input = String.from("doctor.dm");
    // A program that no cache has, built and started for real.
    session.options.release = hasCompiler;
    session.text = Some(`function main(): void { println("works"); } // ${DateTime.now()}`);
    session.quiet = true;
    const result = session.runQuietly([], Duration.fromSeconds(60));
    const works = (result.get("stdout") ?? &Json.Null).asText() == "works\n";
    clear();
    line("programs", marked(works, works ? "can be built and started" : "cannot be built or started"));
    const delay = (result.get("milliseconds") ?? &Json.Null).asInt() ?? 0;
    if (system() == System.MacOs && delay > 60) {
        line("", `macOS examined the new program for ${delay} ms before its first start.`);
        line("", "Allow your terminal under Privacy & Security > Developer Tools to avoid this.");
    }
    return ok && works ? 0 : 1;
}

// Words that can follow `doom` in the help text.
function commandNames(usage: str): Vector<str> {
    let out = Vector<str>.new();
    for (const line of usage.lines()) {
        if (!line.startsWith("  ") || line.startsWith("  -") || line.startsWith("   ")) { continue; }
        out.push(line.trim().split(" ").next() ?? "");
    }
    return out;
}

export function completions(shell: str, usage: str): Step<void> {
    const words = commandNames(usage).join(" ");
    match (shell) {
        "bash" => { println(`complete -o default -W "${words}" doom`); },
        "zsh" => { println(`#compdef doom\n_arguments '1:command:(${words})' '*:file:_files'`); },
        "fish" => { println(`complete -c doom -n __fish_use_subcommand -f -a "${words}"`); },
        _ => { return Err(String.from("'doom completions' needs bash, zsh, or fish")); },
    }
    return Ok();
}
