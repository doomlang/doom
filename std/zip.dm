// ZIP archives with the entries of `std/tar`. Archives and files stay below
// 4 GiB, and encrypted archives cannot be read.
import { ByteWriter } from "./binary.dm";
import { CompressError, deflate, inflate } from "./compress.dm";
import { strFrom } from "./core/intrinsics.dm";
import { isUtf8 } from "./core/text.dm";
import { crc32 } from "./hash.dm";
import { IoError } from "./os.dm";
import { Entry, EntryKind, extractEntries } from "./tar.dm";
import { DateTime } from "./time.dm";

const LIMIT: usize = 0xFFFFFFFF;

// Join entries into an archive. The result is null when they do not fit into
// the format, which has room for 65534 entries. Times are kept in steps of two
// seconds, from 1980 to 2107.
export function packZip(entries: []Entry): Vector<u8> | null {
    if (entries.length >= 0xFFFF) { return null; }
    let out = ByteWriter.new();
    let directory = ByteWriter.new();
    for (const entry of entries) {
        const isFolder = entry.kind == EntryKind.Directory;
        const name = isFolder && !entry.name.endsWith("/") ? `${entry.name}/` : entry.name.clone();
        const type: u32 = match (&entry.kind) { File => 0o100000, Directory => 0o040000, Link(_) => 0o120000 };
        const content = match (&entry.kind) { Link(target) => target.bytes(), _ => entry.bytes.asSlice() };
        if (name.length > 0xFFFF || content.length >= LIMIT || out.bytes.length >= LIMIT) { return null; }
        const small = deflate(content);
        const isSmaller = small.length < content.length;
        const stored = isSmaller ? small.asSlice() : content;
        const start = out.bytes.length as u32;

        let common = ByteWriter.new();
        common.littleEndian(20 as u16);
        // Names are UTF-8.
        common.littleEndian(0x0800 as u16);
        common.littleEndian(isSmaller ? 8 as u16 : 0);
        const (day, time) = toDos(entry.modified);
        common.littleEndian(time);
        common.littleEndian(day);
        common.littleEndian(crc32(content));
        common.littleEndian(stored.length as u32);
        common.littleEndian(content.length as u32);
        common.littleEndian(name.length as u16);
        common.littleEndian(0 as u16);

        out.littleEndian(0x04034b50 as u32);
        out.append(&common.bytes);
        out.append(name.bytes());
        out.append(stored);

        directory.littleEndian(0x02014b50 as u32);
        // Made on Unix, so that the permissions count.
        directory.littleEndian(0x0314 as u16);
        directory.append(&common.bytes);
        for (const _ of 0..3) { directory.littleEndian(0 as u16); }
        directory.littleEndian((type | entry.mode & 0o7777) << 16 | (isFolder ? 16 : 0));
        directory.littleEndian(start);
        directory.append(name.bytes());
    }
    const start = out.bytes.length;
    if (start >= LIMIT || directory.bytes.length >= LIMIT) { return null; }
    out.append(&directory.bytes);
    out.littleEndian(0x06054b50 as u32);
    out.littleEndian(0 as u32);
    for (const _ of 0..2) { out.littleEndian(entries.length as u16); }
    out.littleEndian(directory.bytes.length as u32);
    out.littleEndian(start as u32);
    out.littleEndian(0 as u16);
    return Some(out.bytes);
}

function toDos(modified: u64): (u16, u16) {
    const time = DateTime.fromUnixSeconds(modified.min(4354819198) as i64);
    if (time.year < 1980) { return (33, 0); }
    return (((time.year - 1980) as u32 << 9 | time.month << 5 | time.day) as u16, (time.hour << 11 | time.minute << 5 | time.second / 2) as u16);
}

function fromDos(day: u32, time: u32): u64 {
    const text = `${1980 + (day >> 9)}-${pair(day >> 5 & 15)}-${pair(day & 31)}T${pair(time >> 11)}:${pair(time >> 5 & 63)}:${pair((time & 31) * 2)}Z`;
    return match (DateTime.parse(&text)) { Some(parsed) => parsed.unixSeconds() as u64, None => 0 };
}

function pair(value: u32): String { return value < 10 ? `0${value}` : `${value}`; }

function short(bytes: []u8, at: usize): u32 { return bytes[at] as u32 | bytes[at + 1] as u32 << 8; }

function long(bytes: []u8, at: usize): usize { return (short(bytes, at) | short(bytes, at + 2) << 16) as usize; }

// Where the record at the end of the archive starts. A comment can follow it.
function findEnd(bytes: []u8): usize | null {
    if (bytes.length < 22) { return null; }
    const last = bytes.length - 22;
    for (const back of 0..(last.min(0xFFFF) + 1)) {
        const at = last - back;
        if (long(bytes, at) == 0x06054b50 && short(bytes, at + 20) as usize == back) { return at; }
    }
    return null;
}

// Take an archive apart. All files together may have up to `limit` bytes, so
// that a small archive cannot fill the memory. Names are not checked, so use
// `extractZip` to write files.
export function unpackZip(bytes: []u8, limit: usize): Result<Vector<Entry>, CompressError> {
    const end = findEnd(bytes).okOr(CompressError.Invalid)?;
    const (count, size, start) = (short(bytes, end + 10), long(bytes, end + 12), long(bytes, end + 16));
    if (short(bytes, end + 4) != 0 || start > end || size > end - start) { return Err(CompressError.Invalid); }
    let rest = bytes[start..start + size];
    let entries = Vector<Entry>.new();
    let left = limit;
    for (const _ of 0..count) {
        if (rest.length < 46 || long(rest, 0) != 0x02014b50) { return Err(CompressError.Invalid); }
        const (flags, method) = (short(rest, 8), short(rest, 10));
        const (packed, full) = (long(rest, 20), long(rest, 24));
        const nameEnd = 46 + short(rest, 28) as usize;
        const next = nameEnd + short(rest, 30) as usize + short(rest, 32) as usize;
        if (next > rest.length || (flags & 1) != 0) { return Err(CompressError.Invalid); }
        const rawName = rest[46..nameEnd];
        if (!isUtf8(rawName)) { return Err(CompressError.Invalid); }
        const name = unsafe { strFrom(rawName.pointer, rawName.length) };
        if (full > left) { return Err(CompressError.TooLarge); }

        // The sizes of the central directory count, not those before a file.
        const local = long(rest, 42);
        if (local > start || start - local < 30 || long(bytes, local) != 0x04034b50) { return Err(CompressError.Invalid); }
        const from = local + 30 + short(bytes, local + 26) as usize + short(bytes, local + 28) as usize;
        if (from > start || packed > start - from) { return Err(CompressError.Truncated); }
        const stored = bytes[from..from + packed];
        const content = match (method) {
            0 => Vector.from(stored),
            8 => inflate(stored, full)?,
            _ => { return Err(CompressError.Invalid); },
        };
        if (content.length != full || crc32(&content) as usize != long(rest, 16)) { return Err(CompressError.Corrupt); }
        left -= full;

        // Only archives from Unix and macOS have permissions.
        const system = short(rest, 4) >> 8;
        const attributes = system == 3 || system == 19 ? short(rest, 40) : 0;
        const isLink = (attributes & 0o170000) == 0o120000;
        const isFolder = name.endsWith("/");
        const kind: EntryKind = isFolder ? EntryKind.Directory
            : isLink ? EntryKind.Link(String.fromUtf8(&content).okOr(CompressError.Invalid)?) : EntryKind.File;
        const mode = attributes == 0 ? (isFolder ? 0o755 as u32 : 0o644) : attributes & 0o7777;
        entries.push(Entry {
            name: String.from(name), kind: kind, mode: mode, modified: fromDos(short(rest, 14), short(rest, 12)),
            bytes: isLink ? Vector.new() : content,
        });
        rest = rest[next..];
    }
    return Ok(entries);
}

// Unpack an archive from anybody into a directory, with the rules of
// `extractTar`. All files together may have up to `limit` bytes.
export function extractZip(bytes: []u8, directory: str, limit: usize): Result<void, IoError> {
    return match (unpackZip(bytes, limit)) {
        Ok(entries) => extractEntries(&entries, directory),
        Err(_) => Err(IoError.InvalidData),
    };
}
