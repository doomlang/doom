import { IoError, checkStatus } from "./os.dm";
import { readSome, writeAll } from "./io.dm";
import { strFrom } from "./core/intrinsics.dm";

extern "C" {
    function doom_rt_argument_count(): i32;
    function doom_rt_argument(index: i32): *const u8;
    function doom_rt_c_length(text: *const u8): usize;
    function doom_rt_executable(to: *mut u8, limit: usize): i64;
    function doom_rt_exit(status: i32): never;
    function doom_rt_environment(name: *const u8, length: usize): *const u8;
    function doom_rt_spawn(argv: *const *const u8, directory: *const u8, changes: *const *const u8, streams: *mut i64): i64;
    function doom_rt_wait(process: i64): i64;
    function doom_rt_kill(process: i64): i64;
    function doom_rt_process_id(): i64;
    function doom_rt_close(file: i64): i64;
}

unsafe function fromC(text: *const u8): String {
    const view = strFrom(text, doom_rt_c_length(text));
    return String.fromUtf8(view.bytes()) ?? String.from("?");
}

// Command-line arguments without the program name.
export function args(): Vector<String> {
    let out = Vector<String>.new();
    unsafe {
        for (const i of 1..doom_rt_argument_count().max(1)) { out.push(fromC(doom_rt_argument(i))); }
    }
    return out;
}

// The path used to start this program.
export function programName(): String {
    return unsafe { fromC(doom_rt_argument(0)) };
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

export enum Stream { Inherit, Discard, Pipe }

export struct Output {
    status: i32;
    stdout: Vector<u8>;
}

// Pointers to strings that end in zero, followed by a null pointer.
function terminated(items: []String): Vector<*const u8> {
    let pointers = Vector<*const u8>.new();
    for (const item of items) { pointers.push(item.asStr().pointer); }
    pointers.push(0 as *const u8);
    return pointers;
}

// Describes a program to start. Arguments are passed without a shell.
export struct Command {
    private arguments: Vector<String>;
    private directory: String;
    private variables: Vector<String>;
    private streams: [i64; 3];

    function new(program: str): Command {
        let arguments = Vector<String>.new();
        arguments.push(`${program}\0`);
        return Command { arguments: arguments, directory: String.new(), variables: Vector.new(), streams: [-1, -1, -1] };
    }

    function arg(self: &mut Command, value: str): void {
        self.arguments.push(`${value}\0`);
    }

    function workingDirectory(self: &mut Command, path: str): void {
        self.directory = `${path}\0`;
    }

    // Set an environment variable for the program.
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

    function spawn(self: &Command): Result<Child, IoError> {
        const pointers = terminated(&self.arguments);
        const changes = terminated(&self.variables);
        let streams = self.streams;
        const directory = self.directory.length == 0 ? 0 as *const u8 : self.directory.asStr().pointer;
        const process = checkStatus(unsafe {
            doom_rt_spawn(pointers.asSlice().pointer, directory, changes.asSlice().pointer, &mut streams[0])
        })?;
        return Ok(Child { process: process, streams: streams, waited: false });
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

// A running program. Destruction closes its pipes and does not stop it.
export struct Child {
    readonly process: i64;
    private streams: [i64; 3];
    private waited: bool;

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
        self.waited = true;
        return Ok(checkStatus(unsafe { doom_rt_wait(self.process) })? as i32);
    }

    function kill(self: &mut Child): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_kill(self.process) })?;
        return Ok();
    }

    function drop(self: &mut Child): void {
        for (const stream of self.streams) {
            if (stream >= 0) { unsafe { doom_rt_close(stream); } }
        }
    }
}
