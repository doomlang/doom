// Command-line options.
import { Graph } from "./package.dm";
import { environment } from "std/process";

export struct Options {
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
    // C compilers to run at the same time, or 0 for one per processor.
    jobs: usize;
    // Build without an operating system.
    freestanding: bool;
    library: bool;
    // Report how long each step takes.
    timings: bool;
    // Where a new dependency comes from.
    origin: Map<String, String>;
    // C sources of packages.
    native: Vector<String>;
    graph: Graph;
}

export function parseOptions(all: []String): Result<Options, String> {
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
        jobs: 0,
        freestanding: false,
        library: false,
        timings: false,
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
            "--jobs" => {
                const count = value.parseU64();
                if (count == null || count! == 0) { return Err(String.from("'--jobs' needs a positive number")); }
                options.jobs = count! as usize;
            },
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
