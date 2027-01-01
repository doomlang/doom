// Standard input and output, and buffers for files and sockets.
import { Display, Iterator } from "./core/interfaces.dm";
import { maxValue } from "./core/intrinsics.dm";
import { String } from "./string.dm";
import { Vector } from "./vector.dm";
import { IoError, checkStatus } from "./os.dm";

extern "C" {
    function doom_rt_write(file: i64, from: *const u8, count: usize): i64;
    function doom_rt_read(file: i64, to: *mut u8, count: usize): i64;
    function doom_rt_is_terminal(file: i64): i64;
}

// Write every byte to an open file descriptor.
export function writeAll(file: i64, bytes: []u8): Result<void, IoError> {
    let rest = bytes;
    while (rest.length > 0) {
        const count = checkStatus(unsafe { doom_rt_write(file, rest.pointer, rest.length) })?;
        if (count == 0) { return Err(IoError.Other); }
        rest = rest[count as usize..];
    }
    return Ok();
}

// Append up to `limit` bytes and return the count. Zero means end of input.
export function readSome(file: i64, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
    let chunk: [u8; 16384] = [0; 16384];
    const count = limit.min(16384);
    const done = checkStatus(unsafe { doom_rt_read(file, &mut chunk[0], count) })? as usize;
    out.append(chunk[0..done]);
    return Ok(done);
}

// Standard output helpers ignore write errors, such as a closed pipe.
export function print<T extends Display>(value: &T): void {
    let text = String.new();
    value.format(&mut text);
    const _ = writeAll(1, text.asStr().bytes());
}

export function println<T extends Display>(value: &T): void {
    let text = String.new();
    value.format(&mut text);
    text.push("\n");
    const _ = writeAll(1, text.asStr().bytes());
}

export function printError<T extends Display>(value: &T): void {
    let text = String.new();
    value.format(&mut text);
    text.push("\n");
    const _ = writeAll(2, text.asStr().bytes());
}

// Read one line without its ending. Returns null at the end of input.
export function readLine(): Result<String | null, IoError> {
    let line = Vector<u8>.new();
    let byte: [u8; 1] = [0];
    while (true) {
        const count = checkStatus(unsafe { doom_rt_read(0, &mut byte[0], 1) })?;
        if (count == 0) {
            if (line.length == 0) { return Ok(null); }
            break;
        }
        if (byte[0] == '\n') { break; }
        line.push(byte[0]);
    }
    if (line.length > 0 && line[line.length - 1] == '\r') { line.truncate(line.length - 1); }
    const text = String.fromUtf8(&line);
    if (text == null) { return Err(IoError.InvalidData); }
    return Ok(text);
}

// Read everything from standard input.
export function readInput(): Result<Vector<u8>, IoError> {
    let out = Vector<u8>.new();
    while (readSome(0, 16384, &mut out)? > 0) {}
    return Ok(out);
}

// Whether an open file descriptor is a terminal.
export function isTerminal(file: i64): bool {
    return unsafe { doom_rt_is_terminal(file) } == 1;
}

// Something that bytes come from, such as a file, a connection, or the output of
// a program.
export interface Reader {
    // Append up to `limit` bytes and return the count. Zero means the end.
    function read(self: &mut Self, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>;

    // Append everything until the end.
    function readToEnd(self: &mut Self, out: &mut Vector<u8>): Result<void, IoError> {
        while (self.read(65536, out)? > 0) {}
        return Ok();
    }
}

// Something that takes bytes, such as a file, a connection, or the input of a
// program.
export interface Writer {
    // Write every byte.
    function write(self: &mut Self, bytes: []u8): Result<void, IoError>;

    function writeText(self: &mut Self, text: str): Result<void, IoError> {
        return self.write(text.bytes());
    }
}

// Reads from a source in large pieces and gives lines or exact counts of bytes.
// Files of any size fit, because it only keeps the current piece:
// `for (const line of BufferedReader.new(File.open(path)?)) { ... }`. Each line is
// a `Result`.
export struct BufferedReader<R extends Reader> {
    private source: R;
    private buffer: Vector<u8>;
    private start: usize;
    private ended: bool;
    // Whether the source could not be read, which ends a loop over the lines.
    private failed: bool;
    private limit: usize;

    function new(source: R): BufferedReader<R> {
        return BufferedReader.withLimit(source, maxValue<usize>());
    }

    // A longer line is an `InvalidData` error. Use this for senders that you do not
    // trust, who could fill the memory with a line that never ends.
    function withLimit(source: R, limit: usize): BufferedReader<R> {
        return BufferedReader { source: source, buffer: Vector.new(), start: 0, ended: false, failed: false, limit: limit };
    }

    // What it reads from, for example to answer on the same connection. Bytes that
    // are in the buffer are no longer there.
    function inner(self: &mut BufferedReader<R>): &mut R {
        return &mut self.source;
    }

    // Read another piece, and return false at the end.
    private function fill(self: &mut BufferedReader<R>): Result<bool, IoError> {
        if (self.ended) { return Ok(false); }
        self.buffer.removeRange(0, self.start);
        self.start = 0;
        self.failed = true;
        self.ended = self.source.read(65536, &mut self.buffer)? == 0;
        self.failed = false;
        return Ok(!self.ended);
    }

    // The next line without its ending, or null at the end.
    function readLine(self: &mut BufferedReader<R>): Result<String | null, IoError> {
        const newline: u8 = '\n';
        let known: usize = 0;
        while (true) {
            const rest = &self.buffer[self.start..];
            const found = rest[known..].indexOf(&newline);
            known = found == null ? rest.length : known + found!;
            if (known > self.limit) {
                self.failed = true;
                return Err(IoError.InvalidData);
            }
            if (found != null) { break; }
            if (!self.fill()?) {
                if (known == 0) { return Ok(null); }
                break;
            }
        }
        let line = &self.buffer[self.start..self.start + known];
        if (line.endsWith("\r".bytes())) { line = line[..line.length - 1]; }
        const text = String.fromUtf8(line);
        self.start = (self.start + known + 1).min(self.buffer.length);
        return text == null ? Err(IoError.InvalidData) : Ok(text);
    }

    // Exactly `count` bytes, or null at the end. An end in the middle of them is an
    // `InvalidData` error.
    function readExactly(self: &mut BufferedReader<R>, count: usize): Result<Vector<u8> | null, IoError> {
        while (self.buffer.length - self.start < count) {
            if (self.fill()?) { continue; }
            return self.buffer.length == self.start ? Ok(null) : Err(IoError.InvalidData);
        }
        const bytes = Vector.from(&self.buffer[self.start..self.start + count]);
        self.start += count;
        return Ok(bytes);
    }
}

extend<R extends Reader> BufferedReader<R> implements Reader {
    function read(self: &mut BufferedReader<R>, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        if (self.start == self.buffer.length) { return self.source.read(limit, out); }
        const count = limit.min(self.buffer.length - self.start);
        out.append(&self.buffer[self.start..self.start + count]);
        self.start += count;
        return Ok(count);
    }
}

extend<R extends Reader> BufferedReader<R> implements Iterator<Result<String, IoError>> {
    function next(self: &mut BufferedReader<R>): Result<String, IoError> | null {
        if (self.failed) { return null; }
        return match (self.readLine()) {
            Ok(null) => null,
            Ok(Some(line)) => Ok(line),
            Err(error) => Err(error),
        };
    }
}

// An open file descriptor that belongs to somebody else.
struct Descriptor implements Reader {
    file: i64;

    function read(self: &mut Descriptor, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        return readSome(self.file, limit, out);
    }
}

// Reads lines from an open file descriptor in large pieces. Use only one reader for
// a file.
export struct LineReader {
    private lines: BufferedReader<Descriptor>;

    function new(file: i64): LineReader {
        return LineReader { lines: BufferedReader.new(Descriptor { file: file }) };
    }

    function stdin(): LineReader {
        return LineReader.new(0);
    }

    // The next line without its ending, or null at the end.
    function read(self: &mut LineReader): Result<String | null, IoError> {
        return self.lines.readLine();
    }
}

// Collects output and writes it in large pieces.
export struct BufferedWriter {
    private file: i64;
    private buffer: Vector<u8>;

    function new(file: i64): BufferedWriter {
        return BufferedWriter { file: file, buffer: Vector.new() };
    }

    function stdout(): BufferedWriter {
        return BufferedWriter.new(1);
    }

    function write(self: &mut BufferedWriter, text: str): Result<void, IoError> {
        self.buffer.append(text.bytes());
        if (self.buffer.length >= 65536) { return self.flush(); }
        return Ok();
    }

    function flush(self: &mut BufferedWriter): Result<void, IoError> {
        writeAll(self.file, &self.buffer)?;
        self.buffer.clear();
        return Ok();
    }

    function drop(self: &mut BufferedWriter): void {
        const _ = self.flush();
    }
}
