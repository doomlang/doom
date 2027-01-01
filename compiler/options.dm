// Command-line options.
import { Graph } from "./package.dm";
import { withSlashes } from "./paths.dm";
import { unknownOption } from "./usage.dm";
import { environment } from "std/process";
import { Duration } from "std/time";

export const VERSION = "0.5.0";

export struct Options implements Clone {
    command: String;
    input: String;
    output: String;
    emit: String;
    target: String;
    cc: String;
    // Who writes the machine code: "native", "c", or empty for the best one.
    backend: String;
    runner: String;
    flags: Vector<String>;
    // Flags that optimize across the C files of a release build.
    crossFile: Vector<String>;
    links: Vector<String>;
    rest: Vector<String>;
    // Every path that was given. `input` is the last one.
    paths: Vector<String>;
    release: bool;
    // Report instead of writing.
    checkOnly: bool;
    locked: bool;
    // C compilers to run at the same time, or 0 for one per processor.
    jobs: usize;
    // Build without an operating system.
    freestanding: bool;
    // Whether a program opens a console on Windows.
    console: bool;
    library: bool;
    // Report how long each step takes.
    timings: bool;
    // Describe results as JSON.
    json: bool;
    all: bool;
    // For all projects of a user.
    global: bool;
    // Between the processes of `doom test`: also give diagnostics as text,
    // "plain" or with "color".
    rendered: String;
    undo: bool;
    // Read a token instead of asking the website.
    pasted: bool;
    // How long programs can run when their output is collected.
    limit: Duration;
    // Where a new dependency comes from.
    origin: Map<String, String>;
    // C sources of packages.
    native: Vector<String>;
    graph: Graph;
}

const WITH_VALUE: [str; 17] = [
    "-o", "--emit", "--jobs", "--timeout", "--target", "--cc", "--runner", "--cflag", "--link", "--path", "--git", "--tag",
    "--branch", "--commit", "--version", "--rendered", "--backend",
];

export function parseOptions(all: []String): Result<Options, String> {
    let options = Options {
        command: all.length > 0 ? all[0].clone() : String.from("help"),
        input: String.new(),
        output: String.new(),
        emit: String.from("exe"),
        target: String.new(),
        cc: environment("DOOM_CC") ?? String.from("clang"),
        backend: environment("DOOM_BACKEND") ?? String.new(),
        runner: String.new(),
        flags: Vector.new(),
        crossFile: Vector.new(),
        links: Vector.new(),
        rest: Vector.new(),
        paths: Vector.new(),
        release: false,
        checkOnly: false,
        locked: false,
        jobs: 0,
        freestanding: false,
        console: true,
        library: false,
        timings: false,
        json: false,
        all: false,
        global: false,
        rendered: String.new(),
        undo: false,
        pasted: false,
        limit: Duration.fromSeconds(10),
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
        if (item == "--json") {
            options.json = true;
            continue;
        }
        if (item == "--all") {
            options.all = true;
            continue;
        }
        if (item == "--global") {
            options.global = true;
            continue;
        }
        if (item == "--undo") {
            options.undo = true;
            continue;
        }
        if (item == "--token") {
            options.pasted = true;
            continue;
        }
        if (item == "--timings") {
            options.timings = true;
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
            // `doom eval` gets a program here instead of a path.
            const path = options.command == "eval" ? String.from(item) : withSlashes(item);
            options.input = path.clone();
            options.paths.push(path);
            if (options.command == "run" || options.command == "eval") {
                if (i < all.length && all[i] == "--") { i += 1; }
                while (i < all.length) {
                    options.rest.push(all[i].clone());
                    i += 1;
                }
            }
            continue;
        }
        if (item == "--help" || item == "-h") {
            // `doom build --help` is `doom help build`.
            options.input = options.command.clone();
            options.command = String.from("help");
            break;
        }
        if (!WITH_VALUE.contains(&item)) { return Err(unknownOption(item)); }
        if (i == all.length) { return Err(`option '${item}' needs a value`); }
        const value = all[i].clone();
        i += 1;
        match (item) {
            "-o" => { options.output = withSlashes(&value); },
            "--emit" => { options.emit = value; },
            "--jobs" => {
                const count = value.parseU64();
                if (count == null || count! == 0) { return Err(String.from("'--jobs' needs a positive number")); }
                options.jobs = count! as usize;
            },
            "--timeout" => {
                const seconds = value.parseF64();
                if (seconds == null || !(seconds! > 0.0 && seconds! < 1000000.0)) {
                    return Err(String.from("'--timeout' needs a number of seconds"));
                }
                options.limit = Duration.fromMilliseconds((seconds! * 1000.0) as i64);
            },
            "--rendered" => { options.rendered = value; },
            "--target" => { options.target = value; },
            "--cc" => { options.cc = value; },
            "--backend" => {
                if (value != "native" && value != "c") { return Err(String.from("'--backend' needs 'native' or 'c'")); }
                options.backend = value;
            },
            "--runner" => { options.runner = value; },
            "--cflag" => { options.flags.push(value); },
            "--link" => { options.links.push(value); },
            "--path" | "--git" | "--tag" | "--branch" | "--commit" | "--version" => {
                options.origin.set(String.from(item[2..]), value);
            },
            _ => {},
        }
    }
    return Ok(options);
}
