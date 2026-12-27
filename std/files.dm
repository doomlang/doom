import { byteAt, byteLength, pushByte, truncateBytes } from "std/bytes";
import { openRead, openWrite, readByte, writeByte, tryReadFile, tryWriteFile } from "std/fs";

// Append up to limit bytes. If the file exceeds the limit, restore output.
export function readBounded(path: &ByteBuffer, limit: i32, output: &mut ByteBuffer): bool {
    const start = byteLength(output);
    if (limit < 0 || limit > 1048576 - start) { return false; }
    const file = openRead(path);
    let count = 0;
    let byte = readByte(file);
    while (byte != -1) {
        if (count == limit) {
            truncateBytes(output, start);
            return false;
        }
        pushByte(output, byte);
        count = count + 1;
        byte = readByte(file);
    }
    return true;
}

// The bootstrap runtime creates the destination exclusively and reports I/O
// failures as traps. The owned handle closes on scope exit.
export function writeNew(path: &ByteBuffer, bytes: &ByteBuffer): void {
    const file = openWrite(path);
    let i = 0;
    const length = byteLength(bytes);
    while (i < length) {
        writeByte(file, byteAt(bytes, i));
        i = i + 1;
    }
}


export struct FileRead {
    status: i32;
    appended: i32;
}

// Return the portable status and the number of bytes appended.
export function readFile(path: &ByteBuffer, limit: i32, output: &mut ByteBuffer): FileRead {
    const start = byteLength(output);
    const status = tryReadFile(path, limit, output);
    return FileRead { status: status, appended: byteLength(output) - start };
}

// Return the portable status for exclusive creation and writing.
export function writeFileNew(path: &ByteBuffer, input: &ByteBuffer): i32 {
    return tryWriteFile(path, input);
}
