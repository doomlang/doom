// Standard input and output, and buffers for files and sockets.
import { Display } from "./core/interfaces.dm";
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

// Reads lines in large pieces. Use only one reader for a file.
export struct LineReader {
    private file: i64;
    private buffer: Vector<u8>;
    private start: usize;
    private ended: bool;

    function new(file: i64): LineReader {
        return LineReader { file: file, buffer: Vector.new(), start: 0, ended: false };
    }

    function stdin(): LineReader {
        return LineReader.new(0);
    }

    // The next line without its ending, or null at the end.
    function read(self: &mut LineReader): Result<String | null, IoError> {
        let scanned = self.start;
        while (true) {
            while (scanned < self.buffer.length && self.buffer[scanned] != '\n') { scanned += 1; }
            const isWhole = scanned < self.buffer.length;
            if (isWhole || self.ended) {
                if (!isWhole && scanned == self.start) { return Ok(null); }
                const end = scanned > self.start && self.buffer[scanned - 1] == '\r' ? scanned - 1 : scanned;
                const text = String.fromUtf8(&self.buffer[self.start..end]);
                self.start = isWhole ? scanned + 1 : scanned;
                return text == null ? Err(IoError.InvalidData) : Ok(text);
            }
            self.buffer.removeRange(0, self.start);
            scanned -= self.start;
            self.start = 0;
            self.ended = readSome(self.file, 65536, &mut self.buffer)? == 0;
        }
        return Ok(null);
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
