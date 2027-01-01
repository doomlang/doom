// The bytes that a buffered reader has, and the lines in them.
import { String } from "../string.dm";
import { Vector } from "../vector.dm";
import { IoError } from "../os.dm";

export struct LineBuffer {
    bytes: Vector<u8>;
    start: usize;
    // How many bytes after `start` are known to have no line ending.
    private known: usize;
    private limit: usize;
    // Whether a line is longer than the limit, which ends a loop over the lines.
    isTooLong: bool;

    function new(limit: usize): LineBuffer {
        return LineBuffer { bytes: Vector.new(), start: 0, known: 0, limit: limit, isTooLong: false };
    }

    // What nobody took yet.
    function rest(self: &LineBuffer): []u8 { return &self.bytes[self.start..]; }

    // Forget what was taken, to have space for another piece.
    function compact(self: &mut LineBuffer): void {
        self.bytes.removeRange(0, self.start);
        self.start = 0;
    }

    // Take the next line without its ending. Null means that more bytes are
    // needed, and at the end that there are no more lines.
    function takeLine(self: &mut LineBuffer, ended: bool): Result<String | null, IoError> {
        const rest = &self.bytes[self.start..];
        const found = rest[self.known..].indexOf(&'\n');
        const length = found == null ? rest.length : self.known + found!;
        if (length > self.limit) {
            self.isTooLong = true;
            return Err(IoError.InvalidData);
        }
        if (found == null && (!ended || length == 0)) {
            self.known = length;
            return Ok(null);
        }
        let line = rest[..length];
        if (line.endsWith("\r".bytes())) { line = line[..line.length - 1]; }
        const text = String.fromUtf8(line);
        self.take(length + 1);
        return text == null ? Err(IoError.InvalidData) : Ok(text);
    }

    // Take exactly `count` bytes, or null if more are needed.
    function takeExactly(self: &mut LineBuffer, count: usize): Vector<u8> | null {
        if (self.bytes.length - self.start < count) { return null; }
        const bytes = Vector.from(&self.bytes[self.start..self.start + count]);
        self.take(count);
        return bytes;
    }

    // Move up to `limit` bytes to another list and return their number.
    function takeSome(self: &mut LineBuffer, limit: usize, out: &mut Vector<u8>): usize {
        const count = limit.min(self.bytes.length - self.start);
        out.append(&self.bytes[self.start..self.start + count]);
        self.take(count);
        return count;
    }

    private function take(self: &mut LineBuffer, count: usize): void {
        self.start = (self.start + count).min(self.bytes.length);
        self.known = 0;
    }
}
