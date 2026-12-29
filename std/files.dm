import { readU32LE } from "std/binary";
import { byteAt, byteLength, newBuffer, pushByte, truncateBytes } from "std/bytes";
import { tryMakeDir, tryReplaceFile, tryListDir, openRead, openWrite, readByte, writeByte, tryReadFile, tryWriteFile,
    tryOpenRead, tryOpenWrite, streamStatus, tryReadChunk, tryWriteChunk } from "std/fs";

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

export struct FileCopy {
    status: i32;
    copied: i64;
}

// Create the destination exclusively and copy with a reusable buffer.
// On a transfer error the destination may contain the reported prefix.
export function copyFileNew(source: &ByteBuffer, destination: &ByteBuffer, chunkSize: i32): FileCopy {
    if (chunkSize <= 0 || chunkSize > 1048576) { return FileCopy { status: 4, copied: 0 }; }
    const input = tryOpenRead(source);
    const readStatus = streamStatus(input);
    if (readStatus != 0) { return FileCopy { status: readStatus, copied: 0 }; }
    const output = tryOpenWrite(destination);
    const writeStatus = streamStatus(output);
    if (writeStatus != 0) { return FileCopy { status: writeStatus, copied: 0 }; }

    const chunk = newBuffer();
    let copied: i64 = 0;
    while (true) {
        const count = tryReadChunk(input, chunkSize, chunk);
        if (count < 0) { return FileCopy { status: -count, copied: copied }; }
        if (count == 0) { return FileCopy { status: 0, copied: copied }; }
        if (copied > 9223372036854775807 - (count as i64)) { return FileCopy { status: 5, copied: copied }; }
        let offset = 0;
        while (offset < count) {
            const written = tryWriteChunk(output, chunk, offset, count);
            if (written < 0) { return FileCopy { status: -written, copied: copied + (offset as i64) }; }
            if (written == 0) { return FileCopy { status: 6, copied: copied + (offset as i64) }; }
            offset = offset + written;
        }
        copied = copied + (count as i64);
        truncateBytes(chunk, 0);
    }
    return FileCopy { status: 6, copied: copied };
}


export struct DirectoryEntry {
    kind: i32;
    begin: i32;
    end: i32;
}

export function listDirectory(path: &ByteBuffer, entries: &mut ByteBuffer): i32 {
    return tryListDir(path, entries);
}

// Kind 1 is a file, 2 a directory, 3 a symlink, and 4 another entry type.
export function directoryEntry(entries: &ByteBuffer, offset: i32): DirectoryEntry {
    const length = byteLength(entries);
    if (offset >= 0 && offset <= length - 5) {
        const word = readU32LE(&entries, offset + 1);
        const kind = byteAt(entries, offset);
        if (word.valid && word.value > 0 && word.value <= ((length - offset - 5) as i64)
            && kind >= 1 && kind <= 4) {
            return DirectoryEntry { kind: kind, begin: offset + 5, end: offset + 5 + (word.value as i32) };
        }
    }
    return DirectoryEntry { kind: 0, begin: offset, end: offset };
}


// Publish a complete new file at path, replacing an existing entry atomically.
export function writeFileAtomic(path: &ByteBuffer, contents: &ByteBuffer): i32 {
    return tryReplaceFile(path, contents);
}


// Create a single directory. Missing parents and existing entries return a status.
export function makeDirectory(path: &ByteBuffer): i32 {
    return tryMakeDir(path);
}
