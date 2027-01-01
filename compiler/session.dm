// Checks, builds, and runs programs, for the command line and for agents.
import { Compiler } from "./compiler.dm";
import { crossFileFlags } from "./crossfile.dm";
import { Finished } from "./comptime.dm";
import * as driver from "./driver.dm";
import { Entry } from "./driver.dm";
import * as lint from "./lint.dm";
import { Options } from "./options.dm";
import { Project, startsProgram } from "./project.dm";
import { Reuse } from "./reuse.dm";
import { describe } from "./report.dm";
import { describeFile } from "./results.dm";
import { Severity } from "./source.dm";
import { clear, counted, isInteractive, printAbove, printProblem, printSuccess, shortTime, show, showCount, Style, styleOf } from "./terminal.dm";
import { compileProgram, hasShortPointers, headerReader, isNative, isDescribed, objectBytes, programCommand, stem, targetPlatform, targetSystem, temporaryDirectory, Translation } from "./toolchain.dm";
import { Timings } from "./timings.dm";
import { Deque } from "std/deque";
import { canonicalPath, createDirectories, currentDirectory, exists, isDirectory, metadata, readBytes, readDirectory, readText, removeTree, rename, writeBytes, writeText } from "std/fs";
import { printError, writeAll } from "std/io";
import { Json } from "std/json";
import { System } from "std/os";
import { directory, extension, isAbsolute, normalize, relative } from "std/path";
import { args, Child, Command, executablePath, Stream } from "std/process";
import { processorCount } from "std/thread";
import { Duration, Instant } from "std/time";

// Longer than any test runs.
// The status of tests that stop with the panic they expect, see doom_rt.c.
const EXPECTED_PANIC = 102;
const UNLIMITED = Duration.fromSeconds(864000);

export struct Session {
    options: Options;
    home: String;
    // Collect messages instead of printing them.
    quiet: bool;
    diagnostics: Json;
    // Source text that takes the place of the input file.
    text: String | null;
    period: u32;

    function new(options: Options, home: str): Session {
        const quiet = options.json;
        return Session {
            options: options, home: String.from(home), quiet: quiet, diagnostics: Json.array(), text: null, period: 0,
        };
    }

    private function fail(self: &mut Session, message: str): void {
        if (self.quiet) {
            let item = Json.object();
            item.set("severity", Json.from("error"));
            item.set("message", Json.from(message));
            self.diagnostics.push(item);
        } else {
            printProblem(message);
        }
    }

    // Print or collect diagnostics and return whether there were no errors.
    private function report(self: &mut Session, compiler: &mut Compiler): bool {
        if (compiler.sources.errors == 0) {
            compiler.checkGenerics();
            compiler.timings.mark("check generic functions");
        }
        if (compiler.sources.errors == 0) {
            compiler.lint();
            compiler.timings.mark("look for warnings");
        }
        const errors = compiler.sources.errors;
        if (self.quiet) {
            const first = self.diagnostics.count();
            describe(&compiler.sources, &mut self.diagnostics);
            if (!self.options.rendered.isEmpty()) {
                self.addRendered(compiler, first, Style { enabled: self.options.rendered == "color" });
            }
            return errors == 0;
        }
        if (compiler.sources.diagnostics.isEmpty()) { return errors == 0; }
        clear();
        const style = styleOf(2);
        const forPeople = isInteractive(2);
        const below = forPeople ? currentDirectory().ok() ?? String.new() : String.new();
        let warnings: usize = 0;
        let fixes: usize = 0;
        for (const item of &compiler.sources.diagnostics) {
            if (item.severity == Severity.Warning) { warnings += 1; }
            if (item.fix != null) { fixes += 1; }
            if (forPeople && item.severity != Severity.Note && (warnings > 1 || item.start != compiler.sources.diagnostics[0].start)) { printError(""); }
            printError(compiler.sources.renderFor(item, style, &below).trimEnd());
        }
        if (errors > 0) {
            const old = self.staleLibrary(compiler);
            if (old != null) { printError(`${style.cyan("note:")} ${old!}`); }
        }
        if (!forPeople) {
            if (warnings > 0) { printError(counted(warnings, "warning")); }
            if (errors > 0) { printError(counted(errors as usize, "error")); }
            return errors == 0;
        }
        const problems = errors == 0 ? style.yellow(counted(warnings, "warning")) : style.red(counted(errors as usize, "error"));
        const others = errors > 0 && warnings > 0 ? `, ${style.yellow(counted(warnings, "warning"))}` : String.new();
        printError(`\n${errors > 0 ? style.bad() : style.yellow("!")} ${problems}${others}`);
        if (fixes > 0) { printError(style.dim(`  'doom fix' can solve ${fixes == 1 && errors as usize + warnings == 1 ? "it" : `${fixes} of them`}`)); }
        return errors == 0;
    }

    // Add the text a person sees to the diagnostics from `first` on.
    private function addRendered(self: &mut Session, compiler: &Compiler, first: usize, style: Style): void {
        const below = currentDirectory().ok() ?? String.new();
        let texts = Vector<String>.new();
        for (const item of &compiler.sources.diagnostics) {
            const text = compiler.sources.renderFor(item, style, &below);
            if (item.severity == Severity.Note && !texts.isEmpty()) {
                texts[texts.length - 1].push(&text);
            } else {
                texts.push(text);
            }
        }
        let out = Json.array();
        for (const i of 0..self.diagnostics.count()) {
            let item = self.diagnostics.asArray()[i].clone();
            if (i >= first && i - first < texts.length) { item.set("rendered", Json.from(&texts[i - first])); }
            out.push(item);
        }
        self.diagnostics = out;
    }

    // A compiler cannot always read a library that is newer than itself,
    // which happens to people who work on both.
    private function staleLibrary(self: &Session, compiler: &Compiler): String | null {
        // Versions from a registry are made for this compiler.
        if (exists(`${self.home}/doom.toml`)) { return null; }
        const program = executablePath().ok()?;
        const built = metadata(&program).ok()?.modified;
        const library = canonicalPath(`${self.home}/std`).ok()?;
        const minute = 60000000000 as i64;
        for (const module of &compiler.modules) {
            const path = canonicalPath(&module.path).ok();
            if (path == null || !path!.startsWith(&`${library}/`)) { continue; }
            const changed = metadata(&module.path).ok();
            if (changed != null && changed!.modified > built + minute) {
                return `the standard library in '${library}' changed after '${program}' was built, build the compiler again with 'sh tools/bootstrap.sh' if these errors are unexpected`;
            }
        }
        return null;
    }

    private function prepare(self: &Session): Compiler {
        let compiler = Compiler.new(`${self.home}/std`);
        compiler.packages = self.options.graph.clone();
        compiler.headers = headerReader(&self.options);
        compiler.narrow = hasShortPointers(&self.options.target);
        compiler.timings = Timings.new(self.options.timings);
        compiler.period = self.period;
        if (self.text != null) { compiler.overlays.set(self.options.input.clone(), self.text!.clone()); }
        return compiler;
    }

    function check(self: &mut Session): bool {
        show("checking");
        const start = Instant.now();
        let compiler = self.prepare();
        if (self.text == null) {
            // Extensions in other files of the program are visible to this one.
            compiler.companion = programAround(&self.options.input) ?? String.new();
        }
        const isLoaded = compiler.load(&self.options.input);
        if (isLoaded) { compiler.analyze(Entry.Library); }
        const ok = isLoaded && compiler.sources.errors == 0;
        const passed = self.report(&mut compiler) && ok;
        const isClean = compiler.sources.diagnostics.isEmpty();
        clear();
        if (passed && isClean && !self.quiet && self.options.command == "check") {
            printSuccess(`no problems ${styleOf(2).dim(`in ${shortTime(start.elapsed())}`)}`);
        }
        return passed;
    }

    private function translate(self: &mut Session, entry: Entry, reuse: &mut Reuse): Translation | null {
        show("checking");
        let compiler = self.prepare();
        const debug = !self.options.release && self.options.emit != "c";
        const program = compiler.load(&self.options.input) ? self.write(&mut compiler, entry, debug) : null;
        const _ = self.report(&mut compiler);
        // Warnings must appear again, and headers depend on other files.
        if (!compiler.sources.diagnostics.isEmpty() || compiler.modules.iterate().some((item) => item.path.endsWith(".h"))) {
            reuse.base.clear();
        }
        for (const module of &compiler.modules) {
            if (self.text == null || module.path != self.options.input) { reuse.add(&module.path); }
        }
        for (const path of &compiler.embedded) { reuse.add(path); }
        return program;
    }

    // Machine code if this compiler can write it, and C otherwise.
    private function write(self: &mut Session, compiler: &mut Compiler, entry: Entry, debug: bool): Translation | null {
        self.options.crossFile.clear();
        if (!isNative(&self.options, &self.home)) { const split = self.shouldSplit(debug); return compiler.translate(entry, debug, split).map((units) => Translation.Units(units)); }
        const main = compiler.analyze(entry);
        if (compiler.sources.errors > 0) { return null; }
        const object = compiler.writeMachineCode(targetPlatform(&self.options), main, entry, isDescribed(&self.options), self.options.release);
        match (object) {
            Ok(bytes) => { return Translation.Machine(bytes); },
            Err(what) => { if (self.options.timings || self.options.backend == "native") { printProblem(`using C because of ${what}`); } },
        }
        const split = self.shouldSplit(debug);
        return compiler.writeC(main, entry, debug, split).map((units) => Translation.Units(units));
    }

    // Whether several C compilers can share the work.
    private function shouldSplit(self: &mut Session, debug: bool): bool {
        self.options.crossFile = crossFileFlags(&self.options);
        const isProgram = self.options.emit == "exe" || self.options.emit == "shared";
        return isProgram && (debug || !self.options.crossFile.isEmpty());
    }

    private function outputPath(self: &Session): String {
        const options = &self.options;
        if (options.output.length > 0) {
            // Windows only starts programs with an extension.
            const isProgram = options.emit == "exe" && targetSystem(options) == System.Windows;
            return isProgram && extension(&options.output).isEmpty() ? `${options.output}.exe` : options.output.clone();
        }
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

    // Build what the options ask for.
    function build(self: &mut Session): bool {
        const start = Instant.now();
        const output = self.outputPath();
        if (self.options.emit == "header") { return self.writeHeader(&output); }
        const kind = self.options.emit.asStr();
        const isLibrary = self.options.freestanding || kind == "obj" || kind == "lib" || kind == "shared";
        const entry = isLibrary ? Entry.Library : Entry.Main;
        let reuse = self.reuse(entry, &output);
        const isCurrent = reuse.isCurrent(&output);
        if (!isCurrent && !self.buildAnew(entry, &output, &mut reuse)) { return false; }
        // Other commands build for a purpose of their own.
        if (self.quiet || self.options.command != "build") { return true; }
        const here = `${currentDirectory().ok() ?? String.new()}/`;
        const path = output.stripPrefix(&here) ?? output;
        if (isCurrent) {
            printSuccess(`${path} is up to date`);
        } else {
            const profile = self.options.release ? "release" : "debug";
            printSuccess(`built ${styleOf(2).bold(path)} ${styleOf(2).dim(`(${profile}) in ${shortTime(start.elapsed())}`)}`);
        }
        return true;
    }

    private function reuse(self: &Session, entry: Entry, output: str): Reuse {
        return Reuse.new(&self.options, &self.home, entry, output, self.text == null ? "" : self.text!.asStr());
    }

    // Build a program for a single use, and return its path. It lies in the
    // cache or, when it cannot be reused, in a directory of its own.
    function buildOnce(self: &mut Session, entry: Entry, directory: str): String | null {
        let reuse = self.reuse(entry, "");
        const suffix = targetSystem(&self.options) == System.Windows ? ".exe" : "";
        const cached = `${reuse.base}${suffix}`;
        if (reuse.isCurrent(&cached)) { return cached; }
        const _ = createDirectories(directory);
        const program = `${directory}/${stem(&self.options.input)}${suffix}`;
        if (!self.buildAnew(entry, &program, &mut reuse)) { return null; }
        // Other processes can run the old program at this moment.
        if (reuse.base.isEmpty() || rename(&program, &cached).isErr()) { return program; }
        reuse.store(&cached);
        return cached;
    }

    private function buildAnew(self: &mut Session, entry: Entry, output: str, reuse: &mut Reuse): bool {
        const program = self.translate(entry, reuse);
        if (program == null) {
            clear();
            return false;
        }
        if (self.options.emit == "c") {
            const written = match (&program!) { Units(units) => writeText(output, &units[0]), Machine(object) => writeBytes(output, &objectBytes(object, targetPlatform(&self.options))) };
            if (written.isErr()) { self.fail(`cannot write '${output}'`); }
            return written.isOk();
        }
        const directory = temporaryDirectory();
        const _ = createDirectories(&directory);
        const result = compileProgram(&self.options, &self.home, &program!, &directory, output);
        const _ = removeTree(&directory);
        clear();
        match (result) {
            Ok(_) => {},
            Err(message) => {
                self.fail(&message);
                return false;
            },
        }
        reuse.store(output);
        return true;
    }

    private function writeHeader(self: &mut Session, output: str): bool {
        let compiler = self.prepare();
        const text = compiler.load(&self.options.input) ? compiler.describeLibrary() : null;
        if (!self.report(&mut compiler) || text == null) { return false; }
        if (writeText(output, &text!).isErr()) {
            self.fail(`cannot write '${output}'`);
            return false;
        }
        return true;
    }

    // Analyze a piece of code that can run inside the compiler, which takes
    // less time than building it.
    private function plain(self: &mut Session, entry: Entry): (Compiler, u32) | null {
        const options = &self.options;
        const isPlain = !options.release && options.target.isEmpty() && options.runner.isEmpty() && options.rest.isEmpty();
        if (self.text == null || !isPlain) { return null; }
        let compiler = self.prepare();
        if (!compiler.load(&options.input)) { return null; }
        const main = compiler.analyze(entry);
        // Problems are reported when the program is built.
        return compiler.sources.diagnostics.isEmpty() ? Some((compiler, main ?? 0)) : null;
    }

    // The result is null when only a real process can run the program.
    private function runInside(self: &mut Session): Finished | null {
        const plain = self.plain(Entry.Main);
        if (plain == null) { return null; }
        let (compiler, main) = plain!;
        return compiler.simulate(main);
    }

    private function testInside(self: &mut Session): Tested | null {
        const plain = self.plain(Entry.Tests);
        if (plain == null) { return null; }
        let (compiler, _) = plain!;
        let results = Vector<(String, Finished)>.new();
        for (const id of compiler.tests().intoIterator()) {
            const name = compiler.text(compiler.ast.get(compiler.instances[id].node).a).toString();
            results.push((name, compiler.simulateTest(id) ?? return null));
        }
        let tested = Tested { passed: 0, failed: 0, tests: Json.array() };
        for (const (name, finished) of &results) {
            const passed = finished.status == 0;
            if (passed) { tested.passed += 1; } else { tested.failed += 1; }
            const output = `${readable(&finished.output)}${readable(&finished.errors)}`;
            if (!self.quiet) { println(`test ${name} ... ${output}${passed ? "ok" : "FAILED"}`); }
            tested.tests.push(testResult(&self.options.input, name, passed, output));
        }
        return tested;
    }

    // Build and run a program in the terminal. Returns its exit status.
    function run(self: &mut Session): i32 {
        const finished = self.runInside();
        clear();
        if (finished != null) {
            const _ = writeAll(1, &finished!.output);
            const _ = writeAll(2, &finished!.errors);
            return finished!.status;
        }
        const directory = `${temporaryDirectory()}-run`;
        const program = self.buildOnce(Entry.Main, &directory);
        let status: i32 = 1;
        if (program != null) {
            let command = programCommand(&self.options, &self.home, &program!);
            for (const item of &self.options.rest) { command.arg(item); }
            status = match (command.run()) {
                Ok(status) => status,
                Err(error) => {
                    self.fail(`cannot run the program: ${error}`);
                    1
                },
            };
        }
        const _ = removeTree(&directory);
        return status;
    }

    // Build and run a program and describe what happened.
    function runQuietly(self: &mut Session, input: []u8 | null, limit: Duration): Json {
        const begin = Instant.now();
        const finished = self.runInside();
        if (finished != null) {
            let out = Json.object();
            out.set("ok", Json.Bool(finished!.status == 0));
            out.set("status", Json.Int(finished!.status as i64));
            out.set("stdout", Json.Text(readable(&finished!.output)));
            out.set("stderr", Json.Text(readable(&finished!.errors)));
            out.set("milliseconds", Json.Int(begin.elapsed().milliseconds()));
            out.set("diagnostics", self.diagnostics.clone());
            return out;
        }
        const directory = `${temporaryDirectory()}-run`;
        const program = self.buildOnce(Entry.Main, &directory);
        let out = Json.object();
        if (program == null) {
            out.set("ok", Json.Bool(false));
        } else {
            let command = programCommand(&self.options, &self.home, &program!);
            for (const item of &self.options.rest) { command.arg(item); }
            const start = Instant.now();
            match (command.capture(input, limit)) {
                Ok(result) => {
                    out.set("ok", Json.Bool(result.status == 0));
                    out.set("status", result.status == null ? Json.Null : Json.Int(result.status! as i64));
                    out.set("stdout", Json.Text(readable(&result.stdout)));
                    out.set("stderr", Json.Text(readable(&result.stderr)));
                    if (result.status == null) { out.set("timedOut", Json.Bool(true)); }
                    out.set("milliseconds", Json.Int(start.elapsed().milliseconds()));
                },
                Err(error) => {
                    self.fail(`cannot run the program: ${error}`);
                    out.set("ok", Json.Bool(false));
                },
            }
        }
        const _ = removeTree(&directory);
        out.set("diagnostics", self.diagnostics.clone());
        return out;
    }

    // Tests

    // Run the tests of the input. One that stops the program does not stop
    // the others.
    function testFile(self: &mut Session, limit: Duration): Tested {
        if (!self.quiet) { println(&self.options.input); }
        const inside = self.testInside();
        if (inside != null) { return inside!; }
        const directory = `${temporaryDirectory()}-test`;
        const _ = createDirectories(&directory);
        const program = self.buildOnce(Entry.Tests, &directory);
        let tested = Tested { passed: 0, failed: 0, tests: Json.array() };
        if (program == null) {
            tested.failed = 1;
        } else {
            let start: usize = 0;
            while (true) {
                const progress = `${directory}/progress-${start}`;
                let command = programCommand(&self.options, &self.home, &program!);
                command.arg(`${start}`);
                command.arg(&progress);
                let status: i32 | null = 1;
                if (self.quiet) {
                    match (command.capture([], limit)) {
                        Ok(result) => {
                            status = result.status;
                            describeTests(&self.options.input, &readable(&result.stdout), &readable(&result.stderr), status == null, &mut tested.tests);
                        },
                        Err(error) => { self.fail(`cannot run the tests: ${error}`); },
                    }
                } else {
                    status = command.run().ok() ?? 1;
                }
                const noted = readBytes(&progress).ok();
                if (noted == null && status == 0) {
                    self.fail(`the tests cannot write to '${directory}', give the command of --runner access to it`);
                    tested.failed += 1;
                    break;
                }
                const count = (noted ?? Vector<u8>.new()).length;
                tested.passed += count as u32;
                if (status == 0) { break; }
                // A panic that the test expected ends the program as well.
                if (status == EXPECTED_PANIC) {
                    start += count;
                    continue;
                }
                if (!self.quiet) { println("FAILED"); }
                tested.failed += 1;
                start += count + 1;
            }
        }
        const _ = removeTree(&directory);
        return tested;
    }

    function test(self: &mut Session): i32 {
        const begin = Instant.now();
        const style = styleOf(1);
        // A person sees what failed instead of everything as it happens.
        const pretty = !self.quiet && isInteractive(1);
        if (pretty) {
            self.quiet = true;
            self.diagnostics = Json.array();
            self.options.rendered = String.from(style.enabled ? "color" : "plain");
            if (!args().contains(&String.from("--timeout"))) { self.options.limit = UNLIMITED; }
        }
        let files = Vector<String>.new();
        for (const path of &self.options.paths) { collectSources(path, true, &mut files); }
        if (self.options.paths.length == 0) {
            const root = self.options.graph.packages.length > 0 ? self.options.graph.packages[0].root.clone() : String.from(".");
            collectSources(&root, true, &mut files);
        }
        let total = Tested { passed: 0, failed: 0, tests: Json.array() };
        const jobs = self.options.jobs == 0 ? processorCount() : self.options.jobs;
        if (files.length > 1 && jobs > 1) {
            self.testTogether(&files, jobs, pretty, &mut total);
            files.clear();
        }
        for (const path of &files) {
            if (self.text == null) { self.options.input = path.clone(); }
            if (pretty) { show("testing"); }
            const first = self.diagnostics.count();
            const tested = self.testFile(self.options.limit);
            total.add(&tested);
            if (pretty) {
                clear();
                print(describeFile(path, tested.tests.asArray(), self.diagnostics.asArray()[first..], style, files.length == 1));
            }
        }
        if (pretty) {
            clear();
            const time = style.dim(`in ${shortTime(begin.elapsed())}`);
            if (total.failed > 0) {
                println(`\n${style.bad()} ${style.red(`${total.failed} failed`)}, ${total.passed} passed ${time}`);
            } else if (total.passed == 0) {
                println(`no tests found, write one as ${style.cyan("test \"name\" { assert(1 + 1 == 2); }")}`);
            } else {
                println(`\n${style.good()} ${style.green(`${total.passed} passed`)} ${time}`);
            }
        } else if (self.quiet) { println(total.describe(&self.diagnostics)); } else { println(`${total.passed} passed, ${total.failed} failed`); }
        return total.failed == 0 ? 0 : 1;
    }

    // Test each file in a process of its own and show the output in order.
    private function testTogether(self: &mut Session, files: []String, jobs: usize, pretty: bool, total: &mut Tested): void {
        const program = executablePath().ok() ?? String.from("doom");
        const arguments = args();
        let running = Deque<Child>.new();
        let next: usize = 0;
        let done: usize = 0;
        if (pretty) { showCount("testing", 0, files.length); }
        while (next < files.length || running.length > 0) {
            if (next < files.length && running.length < jobs) {
                let command = Command.new(&program);
                command.arg("test");
                command.arg(&files[next]);
                if (pretty) {
                    // Options of the user follow and win.
                    command.arg("--timeout");
                    command.arg(`${UNLIMITED.seconds()}`);
                    command.arg("--json");
                    command.arg("--rendered");
                    command.arg(&self.options.rendered);
                }
                // Pass every option on, but not the paths.
                for (const argument of &arguments[1..]) {
                    if (!self.options.paths.contains(argument)) { command.arg(argument); }
                }
                command.arg("--jobs");
                command.arg("1");
                command.stdout(Stream.Pipe);
                match (command.spawn()) {
                    Ok(child) => running.pushBack(child),
                    Err(error) => {
                        self.fail(`cannot start '${program}': ${error}`);
                        total.failed += 1;
                        return;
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
            if (self.quiet) {
                const result = Json.parse(&text).ok() ?? Json.object();
                const failed = (result.get("failed") ?? &Json.Int(1)).asInt() ?? 1;
                total.passed += ((result.get("passed") ?? &Json.Int(0)).asInt() ?? 0) as u32;
                total.failed += (failed == 0 && status != 0 ? 1 : failed) as u32;
                const none = Json.array();
                const tests = (result.get("tests") ?? &none).asArray();
                const diagnostics = (result.get("diagnostics") ?? &none).asArray();
                if (pretty) {
                    // Results arrive in the order of the files.
                    printAbove(&describeFile(&files[done], tests, diagnostics, styleOf(1), false));
                    done += 1;
                    showCount("testing", done, files.length);
                }
                for (const item of tests) { total.tests.push(item.clone()); }
                for (const item of diagnostics) { self.diagnostics.push(item.clone()); }
                continue;
            }
            // The last line is "N passed, M failed".
            const body = text.trimEnd();
            const start = body.lastIndexOf("\n");
            const counts = body[(start == null ? 0 : start! + 1)..].split(" ").collect();
            if (start == null || counts.length != 4) {
                print(&text);
                total.failed += 1;
                continue;
            }
            println(body[..start!]);
            total.passed += (counts[0].parseU64() ?? 0) as u32;
            const bad = (counts[2].parseU64() ?? 0) as u32;
            total.failed += bad == 0 && status != 0 ? 1 : bad;
        }
    }
}

export struct Tested {
    passed: u32;
    failed: u32;
    // What happened in each test, when it was collected.
    tests: Json;

    function add(self: &mut Tested, other: &Tested): void {
        self.passed += other.passed;
        self.failed += other.failed;
        for (const item of other.tests.asArray()) { self.tests.push(item.clone()); }
    }

    function describe(self: &Tested, diagnostics: &Json): Json {
        let out = Json.object();
        out.set("ok", Json.Bool(self.failed == 0));
        out.set("passed", Json.Int(self.passed as i64));
        out.set("failed", Json.Int(self.failed as i64));
        out.set("tests", self.tests.clone());
        out.set("diagnostics", diagnostics.clone());
        return out;
    }
}

function readable(bytes: []u8): String {
    return String.fromUtf8(bytes) ?? String.fromUtf8Lossy(bytes);
}

function testResult(file: str, name: str, passed: bool, output: String): Json {
    let item = Json.object();
    item.set("file", Json.from(file));
    item.set("name", Json.from(name));
    item.set("ok", Json.Bool(passed));
    if (!output.isEmpty()) { item.set("output", Json.Text(output)); }
    return item;
}

// Divide the output of a test program into its tests.
function describeTests(file: str, output: str, errors: str, timedOut: bool, out: &mut Json): void {
    let rest = output;
    while (true) {
        const start = rest.startsWith("test ") ? Some(0 as usize) : rest.indexOf("\ntest ").map((at) => at + 1);
        if (start == null) { return; }
        rest = rest[start! + 5..];
        const end = rest.indexOf(" ... ");
        if (end == null) { return; }
        const name = rest[..end!];
        rest = rest[end! + 5..];
        const next = rest.indexOf("\ntest ");
        const part = next == null ? rest : rest[..next! + 1];
        const isLast = next == null;
        const passed = part.endsWith("ok\n");
        let text = String.from(passed ? part[..part.length - 3] : part);
        if (isLast && !passed) { text.push(errors); }
        let item = testResult(file, name, passed, text);
        if (isLast && timedOut) { item.set("timedOut", Json.Bool(true)); }
        out.push(item);
        if (isLast) { return; }
        rest = rest[next! + 1..];
    }
}

// List the source files below a path, or only those with tests.
export function collectSources(path: str, tests: bool, out: &mut Vector<String>): void {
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

// The program of a package that imports one of its files, named so that its
// imports lead to the same path as the one given.
export function programAround(path: str): String | null {
    if (path != normalize(path)) { return null; }
    const full = canonicalPath(path).ok()?.replace("\\", "/");
    if (startsProgram(readText(&full).ok()?)) { return null; }
    // Without a package, the files of a repository belong together.
    const folder = repositoryOf(&full);
    const program = Project.around(&full, folder == null ? [] : &[folder!], &Map.new())?.programOf(&full)?;
    if (isAbsolute(path)) { return path == &full ? Some(program) : null; }
    const near = relative(&currentDirectory().ok()?, &program);
    return near.startsWith("..") || path.startsWith("..") ? null : Some(near);
}

// The nearest directory above a file that Git keeps.
function repositoryOf(path: str): String | null {
    let place = directory(path);
    while (place.length > 1) {
        if (exists(`${place}/.git`)) { return place.toString(); }
        const above = directory(place);
        if (above.length >= place.length) { break; }
        place = above;
    }
    return null;
}
