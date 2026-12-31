// Archives of files in the tar format, as in `.tar.gz` files together with
// `std/compress`.

export enum EntryKind implements Clone, Equal {
    File,
    Directory,
    // A symbolic link to another path.
    Link(target: String),
}

export struct Entry implements Clone {
    name: String;
    kind: EntryKind;
    // Unix permissions.
    mode: u32;
    // Seconds since 1970.
    modified: u64;
    bytes: Vector<u8>;

    function file(name: str, bytes: []u8): Entry {
        return Entry { name: String.from(name), kind: EntryKind.File, mode: 0o644, modified: 0, bytes: Vector.from(bytes) };
    }

    // Whether the name stays inside of the directory that an archive is
    // unpacked into. Check this before writing files from others.
    function isInside(self: &Entry): bool {
        const name = self.name.asStr();
        if (name.isEmpty() || name.startsWith("/") || name.contains("\\") || name.contains(":") || name.contains("\0")) {
            return false;
        }
        return name.split("/").filter((part) => part == "..").next() == null;
    }
}

const BLOCK: usize = 512;

// Join entries into an archive. The result is null when a value does not fit
// into the format, such as a file of 8 GiB.
export function packTar(entries: []Entry): Vector<u8> | null {
    let out = Vector<u8>.new();
    for (const entry of entries) {
        const link = match (&entry.kind) { Link(target) => target.asStr(), _ => "" };
        if (entry.name.length > 100) { writeLong(76, &entry.name, &mut out)?; }
        if (link.length > 100) { writeLong(75, link, &mut out)?; }
        const kind: u8 = match (&entry.kind) { File => '0', Directory => '5', Link(_) => '2' };
        header(&entry.name, link, kind, entry.mode, entry.modified, entry.bytes.length, &mut out)?;
        out.append(&entry.bytes);
        pad(&mut out);
    }
    // Two empty blocks end an archive.
    out.resize(out.length + 2 * BLOCK, 0);
    return out;
}

function pad(out: &mut Vector<u8>): void {
    out.resize((out.length + BLOCK - 1) / BLOCK * BLOCK, 0);
}

// Text that is too long for a header has an entry of its own, as GNU tar
// writes it.
function writeLong(kind: u8, text: str, out: &mut Vector<u8>): bool | null {
    header("././@LongLink", "", kind, 0o644, 0, text.length + 1, out)?;
    out.append(text.bytes());
    out.push(0);
    pad(out);
    return true;
}

function header(name: str, link: str, kind: u8, mode: u32, modified: u64, size: usize, out: &mut Vector<u8>): bool | null {
    let block: [u8; 512] = [0; 512];
    put(&mut block, 0, name[..cut(name, 100)].bytes());
    putNumber(&mut block, 100, 8, (mode & 0o7777) as u64)?;
    putNumber(&mut block, 108, 8, 0)?;
    putNumber(&mut block, 116, 8, 0)?;
    putNumber(&mut block, 124, 12, size as u64)?;
    putNumber(&mut block, 136, 12, modified)?;
    put(&mut block, 148, "        ".bytes());
    block[156] = kind;
    put(&mut block, 157, link[..cut(link, 100)].bytes());
    put(&mut block, 257, "ustar\x0000".bytes());
    const sum = block.reduce(0 as u64, (total, byte) => total + *byte as u64);
    putNumber(&mut block, 148, 7, sum)?;
    out.append(&block);
    return true;
}

// Where to end a text that must not be longer than a limit.
function cut(text: str, limit: usize): usize {
    let end = text.length.min(limit);
    while (end > 0 && end < text.length && (text.bytes()[end] & 0xC0) == 0x80) { end -= 1; }
    return end;
}

function put(block: &mut [u8; 512], at: usize, bytes: []u8): void {
    block[at..at + bytes.length].copyFrom(bytes);
}

// Octal digits that end with a zero byte.
function putNumber(block: &mut [u8; 512], at: usize, size: usize, value: u64): bool | null {
    let rest = value;
    for (const i of (0..size - 1).reverse()) {
        block[at + i] = '0' + (rest & 7) as u8;
        rest >>= 3;
    }
    block[at + size - 1] = 0;
    return rest == 0 ? Some(true) : null;
}

function textAt(block: []u8): str | null {
    const end = block.indexOf(&0) ?? block.length;
    return textOf(block[..end]);
}

function numberAt(block: []u8): u64 | null {
    // Large values are binary numbers behind a high bit.
    if ((block[0] & 0x80) != 0) {
        let value: u64 = 0;
        for (const byte of block[1..]) { value = value.checkedMul(256)?.checkedAdd(*byte as u64)?; }
        return value;
    }
    const text = textAt(block)?.trim();
    return text.isEmpty() ? Some(0 as u64) : text.parseU64Base(8);
}

// Take an archive apart. The result is null when it is invalid. The two empty
// blocks at the end can be missing, but no part of an entry. Entries that
// are neither files, directories, nor symbolic links are left out.
export function unpackTar(bytes: []u8): Vector<Entry> | null {
    let out = Vector<Entry>.new();
    let rest = bytes;
    let name: String | null = null;
    let link: String | null = null;
    let longSize: u64 | null = null;
    while (!rest.isEmpty()) {
        if (rest.length < BLOCK) { return null; }
        const block = rest[..BLOCK];
        rest = rest[BLOCK..];
        if (block.every((byte) => *byte == 0)) { return out; }
        let sum: u64 = 0;
        for (const i of 0..BLOCK) { sum += i >= 148 && i < 156 ? 32 : block[i] as u64; }
        if (numberAt(block[148..156]) != sum) { return null; }
        const type = block[156];
        const written = numberAt(block[124..136])?;
        // Large files have their size in the entry before them.
        const size = type == 'x' || type == 'L' || type == 'K' ? written : longSize.take() ?? written;
        if (size > rest.length as u64) { return null; }
        const content = rest[..size as usize];
        const padded = (size as usize + BLOCK - 1) / BLOCK * BLOCK;
        if (padded > rest.length) { return null; }
        rest = rest[padded..];
        match (type) {
            'L' => {
                name = textAt(content)?.toString();
                continue;
            },
            'K' => {
                link = textAt(content)?.toString();
                continue;
            },
            'x' => {
                for (const (key, value) of extended(content)?.intoIterator()) {
                    if (key == "path") { name = value; }
                    else if (key == "linkpath") { link = value; }
                    else { longSize = Some(value.parseU64()?); }
                }
                continue;
            },
            _ => {},
        }
        let full = String.from(textAt(block[..100])?);
        const prefix = textAt(block[345..500])?;
        if (textAt(block[257..263]) == "ustar" && !prefix.isEmpty()) { full = `${prefix}/${full}`; }
        full = name.take() ?? full;
        const target = link.take() ?? String.from(textAt(block[157..257])?);
        const kind: EntryKind | null = match (type) {
            '0' | 0 => full.endsWith("/") ? EntryKind.Directory : EntryKind.File,
            '5' => EntryKind.Directory,
            '2' => EntryKind.Link(target),
            _ => null,
        };
        if (kind == null) { continue; }
        const mode = numberAt(block[100..108])?;
        out.push(Entry {
            name: full, kind: kind!, mode: (mode & 0o7777) as u32,
            modified: numberAt(block[136..148])?, bytes: Vector.from(content),
        });
    }
    // Some programs leave the empty blocks at the end out. A name without its
    // entry is a sign that more is missing.
    return out.isEmpty() || name != null || link != null ? null : Some(out);
}

// Unpack an archive from anybody into a directory, which is created if it does
// not exist. Fails with `InvalidData` for damaged archives, and for entries
// that would end up outside of the directory, also by way of a link. Files
// that exist are replaced, and nothing is written through links, as long as
// nobody else changes the directory meanwhile. Entries before the one that
// fails stay.
export function extractTar(bytes: []u8, directory: str): Result<void, IoError> {
    return extractEntries(&unpackTar(bytes).okOr(IoError.InvalidData)?, directory);
}

// Write entries of any archive into a directory, with the same rules as
// `extractTar`.
export function extractEntries(entries: []Entry, directory: str): Result<void, IoError> {
    // Look at everything first, so that most bad archives leave nothing.
    for (const entry of entries) {
        if (!isAllowed(entry)) { return Err(IoError.InvalidData); }
    }
    createDirectories(directory)?;
    // Links come last, so that no other entry can use them.
    for (const wantsLinks of [false, true]) {
        for (const entry of entries) {
            const isLink = match (&entry.kind) { Link(_) => true, _ => false };
            if (isLink != *wantsLinks) { continue; }
            const parts = entry.name.split("/").filter((part) => !part.isEmpty() && *part != ".").collect();
            const isFolder = entry.kind == EntryKind.Directory;
            let path = String.from(directory);
            for (const i of 0..parts.length) {
                path.push("/");
                path.push(parts[i]);
                if (i + 1 < parts.length || isFolder) { enter(&path)?; }
            }
            if (isFolder) { continue; }
            match (linkMetadata(&path)) {
                Ok(known) => { if (known.kind != FileKind.Directory) { removeFile(&path)?; } },
                Err(_) => {},
            }
            match (&entry.kind) {
                Link(target) => { symbolicLink(target, &path)?; },
                _ => {
                    let file = File.createNew(&path)?;
                    file.write(&entry.bytes)?;
                    file.close()?;
                    // Permissions for special users stay out.
                    if (hasModes()) { setMode(&path, entry.mode & 0o777)?; }
                },
            }
        }
    }
    return Ok();
}

function hasModes(): bool {
    return system() != System.Windows && system() != System.Wasi;
}

// Create a directory unless it exists. A link to one does not count.
function enter(path: str): Result<void, IoError> {
    match (linkMetadata(path)) {
        Ok(known) => { return known.kind == FileKind.Directory ? Ok() : Err(IoError.InvalidData); },
        Err(_) => { return createDirectory(path); },
    }
}

// Whether an entry stays inside of the directory.
function isAllowed(entry: &Entry): bool {
    if (!entry.isInside()) { return false; }
    // Windows ignores dots and spaces at the end, and has names for devices.
    if (system() == System.Windows && entry.name.split("/").some((part) => part != "." && !isPlainName(part))) { return false; }
    match (&entry.kind) {
        Link(target) => {
            if (target.isEmpty() || target.startsWith("/") || target.contains("\\") || target.contains(":") || target.contains("\0")) { return false; }
            // Steps up are only allowed at the start. Behind the name of
            // another link they could lead anywhere.
            const steps = target.split("/").filter((part) => !part.isEmpty() && *part != ".").collect();
            let ups: usize = 0;
            while (ups < steps.length && steps[ups] == "..") { ups += 1; }
            const depth = entry.name.split("/").filter((part) => !part.isEmpty() && *part != ".").count();
            return ups < depth && !steps[ups..].contains(&"..");
        },
        _ => { return true; },
    }
}

const DEVICES: [str; 6] = ["con", "prn", "aux", "nul", "conin$", "conout$"];

function isPlainName(part: str): bool {
    if (part.isEmpty()) { return true; }
    if (part.endsWith(".") || part.endsWith(" ")) { return false; }
    for (const byte of part.bytes()) { if (*byte < 32 || "<>\"|?*".bytes().contains(byte)) { return false; } }
    const stem = part[..part.indexOf(".") ?? part.length].trim().toLowerAscii();
    const isPort = (stem.startsWith("com") || stem.startsWith("lpt")) && stem.length > 3 && (stem.length > 4 || stem.bytes()[3] >= '0' && stem.bytes()[3] <= '9');
    return !isPort && !DEVICES.contains(&stem.asStr());
}

// Records of the form "LENGTH KEY=VALUE\n". Values of keys that are not known
// here can be binary.
function extended(bytes: []u8): Vector<(String, String)> | null {
    let out = Vector<(String, String)>.new();
    let rest = bytes;
    while (!rest.isEmpty()) {
        const space = rest.indexOf(&' ')?;
        const length = textOf(rest[..space])?.parseU64()?;
        if (length > rest.length as u64 || length <= space as u64 + 1) { return null; }
        const record = rest[space + 1..length as usize - 1];
        rest = rest[length as usize..];
        const equals = record.indexOf(&'=')?;
        const key = textOf(record[..equals])?;
        if (key != "path" && key != "linkpath" && key != "size") { continue; }
        out.push((String.from(key), String.from(textOf(record[equals + 1..])?)));
    }
    return out;
}

// A view of bytes as text, or null when they are not valid UTF-8.
function textOf(bytes: []u8): str | null {
    return isUtf8(bytes) ? unsafe { strFrom(bytes.pointer, bytes.length) } : null;
}

import { strFrom } from "./core/intrinsics.dm";
import { isUtf8 } from "./core/text.dm";
import { createDirectories, createDirectory, File, FileKind, linkMetadata, removeFile, setMode, symbolicLink } from "./fs.dm";
import { IoError, System, system } from "./os.dm";
