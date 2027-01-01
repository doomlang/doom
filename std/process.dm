// Other programs, and the arguments and environment of this one.
import { IoError, System, checkStatus, system } from "./os.dm";
import { readSome, Reader, writeAll, Writer } from "./io.dm";
import { fromC } from "./c.dm";
import { replace } from "./memory.dm";
import { Arc, Atomic, Mutex } from "./sync.dm";
import { Thread, yieldNow } from "./thread.dm";
import { Duration, Instant, sleep } from "./time.dm";

extern "C" {
    function doom_rt_argument_count(): i32;
    function doom_rt_argument(index: i32): *const u8;
    function doom_rt_executable(to: *mut u8, limit: usize): i64;
    function doom_rt_exit(status: i32): never;
    function doom_rt_environment(name: *const u8, length: usize): *const u8;
    function doom_rt_spawn(argv: *const *const u8, raw: *const bool, directory: *const u8, changes: *const *const u8, streams: *mut i64): i64;
    function doom_rt_wait(process: i64): i64;
    function doom_rt_wait_for(process: i64, nanoseconds: i64): i64;
    function doom_rt_kill(process: i64): i64;
    function doom_rt_stop(process: i64): i64;
    function doom_rt_catch_interrupts(): void;
    function doom_rt_interrupted(): bool;
    function doom_rt_process_id(): i64;
    function doom_rt_close(file: i64): i64;
}

unsafe function copyText(text: *const u8): String {
    return fromC(text) ?? String.from("?");
}

// Command-line arguments without the program name.
export function args(): Vector<String> {
    let out = Vector<String>.new();
    unsafe {
        for (const i of 1..doom_rt_argument_count().max(1)) { out.push(copyText(doom_rt_argument(i))); }
    }
    return out;
}

// The path used to start this program.
export function programName(): String {
    return unsafe { copyText(doom_rt_argument(0)) };
}

// Absolute path of the running program.
export function executablePath(): Result<String, IoError> {
    let bytes: [u8; 4096] = [0; 4096];
    const count = checkStatus(unsafe { doom_rt_executable(&mut bytes[0], 4096) })?;
    return Ok(String.fromUtf8(bytes[0..count as usize]) ?? String.from("?"));
}

export function environment(name: str): String | null {
    unsafe {
        const value = doom_rt_environment(name.pointer, name.length);
        if (value as usize == 0) { return null; }
        return fromC(value);
    }
}

// Stop immediately. Values in scope are not destroyed.
export function exit(status: i32): never {
    unsafe { doom_rt_exit(status); }
}

export function id(): i64 {
    return unsafe { doom_rt_process_id() };
}

// Let the program finish its work when someone asks it to stop, with Ctrl-C or
// from the system. After this call `interrupted` tells about the first
// request, and a second one ends the program at once.
export function catchInterrupts(): void {
    unsafe { doom_rt_catch_interrupts(); }
}

// Whether the program should stop. Needs `catchInterrupts`.
export function interrupted(): bool {
    return unsafe { doom_rt_interrupted() };
}

export enum Stream { Inherit, Discard, Pipe }

export struct Output {
    status: i32;
    stdout: Vector<u8>;
}

// Everything a program left behind.
export struct Capture {
    // Exit status, or null when the program was stopped after its time limit.
    status: i32 | null;
    stdout: Vector<u8>;
    stderr: Vector<u8>;
}

// Pointers to strings that end in zero, followed by a null pointer.
function terminated(items: []String): Vector<*const u8> {
    let pointers = Vector<*const u8>.new();
    for (const item of items) { pointers.push(item.asStr().pointer); }
    pointers.push(0 as *const u8);
    return pointers;
}

// Describes a program to start. Arguments are passed without a shell.
//
// A name without a directory is looked up in PATH. The current directory does
// not count, not even on Windows. Windows runs batch files (`.bat` and `.cmd`) with `cmd`. They get
// their arguments quoted for it, and `spawn` fails with `InvalidInput` if one
// contains a line break.
export struct Command {
    private arguments: Vector<String>;
    // Which arguments get no quotes.
    private raw: Vector<bool>;
    private directory: String;
    private variables: Vector<String>;
    private streams: [i64; 3];

    function new(program: str): Command {
        let arguments = Vector<String>.new();
        arguments.push(`${program}\0`);
        return Command { arguments: arguments, raw: Vector.from([false]), directory: String.new(), variables: Vector.new(), streams: [-1, -1, -1] };
    }

    function arg(self: &mut Command, value: str): void {
        self.arguments.push(`${value}\0`);
        self.raw.push(false);
    }

    // Add text to the command line of Windows as it is, for programs that do
    // not follow the usual rules for quotes:
    //
    //     command.arg("/d"); command.arg("/s"); command.arg("/c");
    //     command.rawArg("\"echo \"a b\"\"");
    //
    // Never put text from others into it. Programs of other systems get a
    // list of arguments, so there `spawn` fails with `Unsupported`.
    function rawArg(self: &mut Command, text: str): void {
        self.arguments.push(`${text}\0`);
        self.raw.push(true);
    }

    function workingDirectory(self: &mut Command, path: str): void {
        self.directory = `${path}\0`;
    }

    // Set an environment variable for the program.
    @caller
    function variable(self: &mut Command, name: str, value: str): void {
        assert(name.length > 0 && !name.contains("="), "invalid name of an environment variable");
        self.variables.push(`${name}=${value}\0`);
    }

    function stdin(self: &mut Command, stream: Stream): void {
        self.streams[0] = -1 - (stream as i64);
    }

    function stdout(self: &mut Command, stream: Stream): void {
        self.streams[1] = -1 - (stream as i64);
    }

    function stderr(self: &mut Command, stream: Stream): void {
        self.streams[2] = -1 - (stream as i64);
    }

    // Fails with `InvalidInput` when a text contains a zero, because other
    // programs would only see what comes before it.
    function spawn(self: &Command): Result<Child, IoError> {
        const isWhole = (text: &String): bool => text.indexOf("\0") == text.length - 1;
        if (!self.arguments.asSlice().every(isWhole) || !self.variables.asSlice().every(isWhole)) { return Err(IoError.InvalidInput); }
        if (!self.directory.isEmpty() && !isWhole(&self.directory)) { return Err(IoError.InvalidInput); }
        if (system() != System.Windows && self.raw.asSlice().contains(&true)) { return Err(IoError.Unsupported); }
        const pointers = terminated(&self.arguments);
        const changes = terminated(&self.variables);
        let streams = self.streams;
        const directory = self.directory.length == 0 ? 0 as *const u8 : self.directory.asStr().pointer;
        const process = checkStatus(unsafe {
            doom_rt_spawn(pointers.asSlice().pointer, self.raw.asSlice().pointer, directory, changes.asSlice().pointer, &mut streams[0])
        })?;
        return Ok(Child { process: process, streams: streams, status: null });
    }

    // Run to completion and return the exit status.
    function run(self: &Command): Result<i32, IoError> {
        let child = self.spawn()?;
        return child.wait();
    }

    // Run to completion and collect standard output.
    function output(self: &mut Command): Result<Output, IoError> {
        self.stdout(Stream.Pipe);
        let child = self.spawn()?;
        let stdout = Vector<u8>.new();
        while (readSome(child.streams[1], 16384, &mut stdout)? > 0) {}
        const status = child.wait()?;
        return Ok(Output { status: status, stdout: stdout });
    }
}

extend Command {
    // Collect both outputs, and stop the program when it takes longer than
    // the limit. The programs that it started keep running, and what they
    // write after that is not collected. Without an input the program reads that of the caller.
    function capture(self: &mut Command, input: []u8 | null, limit: Duration): Result<Capture, IoError> {
        self.stdin(input == null ? Stream.Inherit : Stream.Pipe);
        self.stdout(Stream.Pipe);
        self.stderr(Stream.Pipe);
        let child = self.spawn()?;
        const (into, output, errors) = (child.streams[0], child.streams[1], child.streams[2]);
        // From here on, the threads close the pipes when they are done.
        child.streams = [-1, -1, -1];
        // Every pipe needs its own thread, because a full one stops the program.
        const (first, second) = (Arc.new(Collected.new()), Arc.new(Collected.new()));
        const (firstOwn, secondOwn) = (first.share(), second.share());
        const _first = Thread.start(move () => readAll(output, firstOwn.get()))?;
        const _second = Thread.start(move () => readAll(errors, secondOwn.get()))?;
        const bytes = Vector<u8>.from(input ?? []);
        // A program that ends without reading its input is not an error.
        const _writer = Thread.start(move () => {
            if (into < 0) { return; }
            const _ = writeAll(into, &bytes);
            unsafe { doom_rt_close(into); }
        })?;
        const start = Instant.now();
        const status = child.waitFor(limit)?;
        if (status == null) {
            child.kill()?;
            const _ = child.wait()?;
        }
        // Programs that it started can still have the pipes, even when it is
        // gone. Do not wait for them longer than for the program itself.
        const rest = Duration.fromNanoseconds((limit.nanoseconds - start.elapsed().nanoseconds).max(100000000));
        const end = Instant.now();
        let tries: u32 = 0;
        while (!(first.get().isDone.load() && second.get().isDone.load()) && end.elapsed() < rest) {
            // The end of the pipes arrives right away, except in that case.
            if (tries < 100) { yieldNow(); } else { sleep(Duration.fromMilliseconds(1)); }
            tries += 1;
        }
        return Ok(Capture { status: status, stdout: first.get().take(), stderr: second.get().take() });
    }
}

// What a thread read so far.
struct Collected {
    bytes: Mutex<Vector<u8>>;
    isDone: Atomic<bool>;

    function new(): Collected {
        return Collected { bytes: Mutex.new(Vector.new()), isDone: Atomic.new(false) };
    }

    function take(self: &Collected): Vector<u8> {
        return self.bytes.with((bytes) => replace(bytes, Vector.new()));
    }
}

function readAll(file: i64, out: &Collected): void {
    while (true) {
        let part = Vector<u8>.new();
        if ((readSome(file, 16384, &mut part).ok() ?? 0) == 0) { break; }
        out.bytes.with((bytes) => bytes.append(&part));
    }
    out.isDone.store(true);
    unsafe { doom_rt_close(file); }
}

// A running program. Destruction closes its pipes and does not stop it.
export struct Child implements Reader, Writer {
    readonly process: i64;
    private streams: [i64; 3];
    // The result after the end. The system can give the number of the process
    // to another one from then on.
    private status: i32 | null;

    // Write to a piped standard input.
    function write(self: &mut Child, bytes: []u8): Result<void, IoError> {
        if (self.streams[0] < 0) { return Err(IoError.InvalidInput); }
        return writeAll(self.streams[0], bytes);
    }

    // Append from a piped standard output. Zero means end of output.
    function read(self: &mut Child, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        if (self.streams[1] < 0) { return Err(IoError.InvalidInput); }
        return readSome(self.streams[1], limit, out);
    }

    // Append from a piped standard error. Zero means end of output.
    function readError(self: &mut Child, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        if (self.streams[2] < 0) { return Err(IoError.InvalidInput); }
        return readSome(self.streams[2], limit, out);
    }

    function closeInput(self: &mut Child): void {
        if (self.streams[0] >= 0) {
            unsafe { doom_rt_close(self.streams[0]); }
            self.streams[0] = -1;
        }
    }

    // Close standard input and wait. Signals report 128 plus their number.
    function wait(self: &mut Child): Result<i32, IoError> {
        self.closeInput();
        if (self.status != null) { return Ok(self.status!); }
        const status = checkStatus(unsafe { doom_rt_wait(self.process) })? as i32;
        self.status = status;
        return Ok(status);
    }

    // Wait for a limited time and return null when the program still runs.
    function waitFor(self: &mut Child, limit: Duration): Result<i32 | null, IoError> {
        if (self.status != null) { return Ok(self.status); }
        const status = unsafe { doom_rt_wait_for(self.process, limit.nanoseconds) };
        return match (checkStatus(status)) {
            Ok(status) => {
                self.status = status as i32;
                Ok(Some(status as i32))
            },
            Err(TimedOut) => Ok(null),
            Err(error) => Err(error),
        };
    }

    // Ask the process to finish. `InvalidInput` after its end was noticed.
    // Unsupported on Windows, where only `kill`
    // works.
    function stop(self: &mut Child): Result<void, IoError> {
        if (self.status != null) { return Err(IoError.InvalidInput); }
        checkStatus(unsafe { doom_rt_stop(self.process) })?;
        return Ok();
    }

    function kill(self: &mut Child): Result<void, IoError> {
        if (self.status != null) { return Err(IoError.InvalidInput); }
        checkStatus(unsafe { doom_rt_kill(self.process) })?;
        return Ok();
    }

    function drop(self: &mut Child): void {
        for (const stream of self.streams) {
            if (stream >= 0) { unsafe { doom_rt_close(stream); } }
        }
    }
}
