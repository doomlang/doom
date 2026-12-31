// Files and directories. Paths are UTF-8 text, and every failure is an IoError.
import { encode } from "./hex.dm";
import { IoError, System, checkStatus, system } from "./os.dm";
import { readSome, writeAll } from "./io.dm";
import { join } from "./path.dm";
import { environment } from "./process.dm";
import { secureBytes } from "./random.dm";
import { Duration, sleep } from "./time.dm";

extern "C" {
    function doom_rt_open(path: *const u8, length: usize, mode: u32): i64;
    function doom_rt_close(file: i64): i64;
    function doom_rt_seek(file: i64, offset: i64, from: i32): i64;
    function doom_rt_sync(file: i64): i64;
    function doom_rt_lock(file: i64, mode: u32, wait: bool): i64;
    function doom_rt_stat(path: *const u8, length: usize, follow: bool, out: *mut i64): i64;
    function doom_rt_set_mode(path: *const u8, length: usize, mode: u32): i64;
    function doom_rt_make_directory(path: *const u8, length: usize): i64;
    function doom_rt_make_private_directory(path: *const u8, length: usize): i64;
    function doom_rt_remove(path: *const u8, length: usize, directory: bool): i64;
    function doom_rt_remove_tree(path: *const u8, length: usize): i64;
    function doom_rt_rename(path: *const u8, length: usize, target: *const u8, targetLength: usize): i64;
    function doom_rt_read_link(path: *const u8, length: usize, to: *mut u8, limit: usize): i64;
    function doom_rt_link(path: *const u8, length: usize, target: *const u8, targetLength: usize, symbolic: bool): i64;
    function doom_rt_same_file(path: *const u8, length: usize, other: *const u8, otherLength: usize): i64;
    function doom_rt_canonical(path: *const u8, length: usize, to: *mut u8, limit: usize): i64;
    function doom_rt_current_directory(to: *mut u8, limit: usize): i64;
    function doom_rt_change_directory(path: *const u8, length: usize): i64;
    function doom_rt_directory_open(path: *const u8, length: usize, out: *mut *mut void): i64;
    function doom_rt_directory_next(state: *mut void, to: *mut u8, limit: usize): i64;
    function doom_rt_directory_close(state: *mut void): void;
}

const READ: u32 = 1;
const WRITE: u32 = 2;
const CREATE: u32 = 4;
const TRUNCATE: u32 = 8;
const EXCLUSIVE: u32 = 16;
const APPEND: u32 = 32;
const PRIVATE: u32 = 64;

export enum SeekFrom { Start, Current, End }

// An open file that closes on destruction.
export struct File {
    readonly handle: i64;

    private function openWith(path: str, mode: u32): Result<File, IoError> {
        const handle = checkStatus(unsafe { doom_rt_open(path.pointer, path.length, mode) })?;
        return Ok(File { handle: handle });
    }

    function open(path: str): Result<File, IoError> {
        return File.openWith(path, READ);
    }

    // Open for writing and discard existing contents.
    function create(path: str): Result<File, IoError> {
        return File.openWith(path, WRITE | CREATE | TRUNCATE);
    }

    // Fail when the path already exists.
    function createNew(path: str): Result<File, IoError> {
        return File.openWith(path, WRITE | CREATE | EXCLUSIVE);
    }

    // Like `createNew`, for a file that other users of the system cannot open,
    // such as one with a key. On Windows, the directory decides about that.
    function createPrivate(path: str): Result<File, IoError> {
        return File.openWith(path, WRITE | CREATE | EXCLUSIVE | PRIVATE);
    }

    function append(path: str): Result<File, IoError> {
        return File.openWith(path, WRITE | CREATE | APPEND);
    }

    function openReadWrite(path: str): Result<File, IoError> {
        return File.openWith(path, READ | WRITE | CREATE);
    }

    // Append up to `limit` bytes. Zero means end of file.
    function read(self: &mut File, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        return readSome(self.handle, limit, out);
    }

    function readToEnd(self: &mut File, out: &mut Vector<u8>): Result<void, IoError> {
        while (self.read(16384, out)? > 0) {}
        return Ok();
    }

    function write(self: &mut File, bytes: []u8): Result<void, IoError> {
        return writeAll(self.handle, bytes);
    }

    function writeText(self: &mut File, text: str): Result<void, IoError> {
        return writeAll(self.handle, text.bytes());
    }

    // Move the position and return its offset from the start.
    function seek(self: &mut File, offset: i64, from: SeekFrom): Result<i64, IoError> {
        return checkStatus(unsafe { doom_rt_seek(self.handle, offset, from as i32) });
    }

    // Flush operating system buffers to storage.
    function sync(self: &mut File): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_sync(self.handle) })?;
        return Ok();
    }

    // Wait until no other open file holds a lock on this one, and lock it, for
    // example so that a program runs only once. It ends with `unlock`, or when the
    // file closes. Programs that do not ask for the lock can still use the file on
    // Linux and macOS, but not on Windows.
    function lock(self: &mut File): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_lock(self.handle, 2, true) })?;
        return Ok();
    }

    // Like `lock`, but several files can hold a shared lock at the same time.
    function lockShared(self: &mut File): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_lock(self.handle, 1, true) })?;
        return Ok();
    }

    // Like `lock`, but false at once when another file holds a lock.
    function tryLock(self: &mut File): Result<bool, IoError> {
        return self.tryLockWith(2);
    }

    function tryLockShared(self: &mut File): Result<bool, IoError> {
        return self.tryLockWith(1);
    }

    private function tryLockWith(self: &mut File, mode: u32): Result<bool, IoError> {
        return match (checkStatus(unsafe { doom_rt_lock(self.handle, mode, false) })) {
            Ok(_) => Ok(true),
            Err(WouldBlock) => Ok(false),
            Err(error) => Err(error),
        };
    }

    function unlock(self: &mut File): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_lock(self.handle, 0, true) })?;
        return Ok();
    }

    // Close and report errors that destruction would ignore.
    function close(self: File): Result<void, IoError> {
        const handle = self.handle;
        forget(self);
        checkStatus(unsafe { doom_rt_close(handle) })?;
        return Ok();
    }

    function drop(self: &mut File): void {
        unsafe { doom_rt_close(self.handle); }
    }
}

import { forget } from "./core/intrinsics.dm";

export function readBytes(path: str): Result<Vector<u8>, IoError> {
    let file = File.open(path)?;
    let out = Vector<u8>.new();
    file.readToEnd(&mut out)?;
    file.close()?;
    return Ok(out);
}

// Read a UTF-8 file. Malformed text reports InvalidData.
export function readText(path: str): Result<String, IoError> {
    const bytes = readBytes(path)?;
    const text = String.fromUtf8(&bytes);
    if (text == null) { return Err(IoError.InvalidData); }
    return Ok(text!);
}

export function writeBytes(path: str, bytes: []u8): Result<void, IoError> {
    let file = File.create(path)?;
    file.write(bytes)?;
    return file.close();
}

export function writeText(path: str, text: str): Result<void, IoError> {
    return writeBytes(path, text.bytes());
}

// Replace a file in one step so readers never see partial contents. The new
// file has the permissions of the old one. When several threads or programs
// replace a file at the same time, one of them is the last.
export function writeAtomic(path: str, bytes: []u8): Result<void, IoError> {
    const mode = system() == System.Windows || system() == System.Wasi ? null : metadata(path).ok().map((known) => known.mode);
    let random: [u8; 8] = [0; 8];
    secureBytes(&mut random)?;
    const temporary = `${path}.${encode(&random)}.tmp`;
    // Nobody else can read the contents before the permissions are right.
    let file = (mode == null ? File.createNew(&temporary) : File.createPrivate(&temporary))?;
    const filled = fillFile(file, &temporary, bytes, mode);
    const done = filled.isOk() ? replaceFile(&temporary, path) : filled;
    if (done.isErr()) { const _ = removeFile(&temporary); }
    return done;
}

function fillFile(target: File, path: str, bytes: []u8, mode: u32 | null): Result<void, IoError> {
    let file = target;
    if (mode != null) { setMode(path, mode!)?; }
    file.write(bytes)?;
    file.sync()?;
    return file.close();
}

// Windows refuses to replace a file for the moment in which somebody else
// does the same, or a scanner looks at it.
function replaceFile(from: str, to: str): Result<void, IoError> {
    if (system() == System.Windows) {
        for (const attempt of 0..60) {
            const done = rename(from, to);
            if (done.err() != IoError.PermissionDenied) { return done; }
            sleep(Duration.fromMilliseconds((attempt as i64).min(20) + 1));
        }
    }
    return rename(from, to);
}

export enum FileKind { File, Directory, SymbolicLink, Other }

export struct Metadata {
    kind: FileKind;
    size: u64;
    // Nanoseconds since the Unix epoch.
    modified: i64;
    mode: u32;
}

function inspect(path: str, follow: bool): Result<Metadata, IoError> {
    let info: [i64; 4] = [0; 4];
    checkStatus(unsafe { doom_rt_stat(path.pointer, path.length, follow, &mut info[0]) })?;
    const kind: FileKind = match (info[0]) {
        1 => FileKind.File,
        2 => FileKind.Directory,
        3 => FileKind.SymbolicLink,
        _ => FileKind.Other,
    };
    return Ok(Metadata { kind: kind, size: info[1] as u64, modified: info[2], mode: info[3] as u32 });
}

export function metadata(path: str): Result<Metadata, IoError> {
    return inspect(path, true);
}

// Describe a symbolic link instead of its target.
export function linkMetadata(path: str): Result<Metadata, IoError> {
    return inspect(path, false);
}

export function exists(path: str): bool {
    return inspect(path, true).isOk();
}

export function isDirectory(path: str): bool {
    return match (inspect(path, true)) {
        Ok(info) => info.kind == FileKind.Directory,
        Err(_) => false,
    };
}

export function setMode(path: str, mode: u32): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_set_mode(path.pointer, path.length, mode) })?;
    return Ok();
}

export function createDirectory(path: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_make_directory(path.pointer, path.length) })?;
    return Ok();
}

// Create a directory and any missing parents.
export function createDirectories(path: str): Result<void, IoError> {
    const isWindows = system() == System.Windows;
    let problem: IoError | null = null;
    let end: usize = 0;
    while (end < path.length) {
        end += 1;
        while (end < path.length && path[end] != '/' && !(isWindows && path[end] == '\\')) { end += 1; }
        const part = path[..end];
        if (isDirectory(part)) { continue; }
        // The start of a path can be a computer, which is no directory. Another
        // process may also have created it first.
        if (createDirectory(part) is Err(error)) { problem = problem ?? error; }
    }
    return problem is Some(error) && !isDirectory(path) ? Err(error) : Ok();
}

export function removeFile(path: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_remove(path.pointer, path.length, false) })?;
    return Ok();
}

export function removeDirectory(path: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_remove(path.pointer, path.length, true) })?;
    return Ok();
}

// Remove a directory tree without following symbolic links, even when
// somebody replaces a directory by a link in the meantime. Only Windows and
// WASI have no protection against that.
export function removeTree(path: str): Result<void, IoError> {
    const done = checkStatus(unsafe { doom_rt_remove_tree(path.pointer, path.length) });
    if (done.err() != IoError.Unsupported) { return done.map((_) => {}); }
    return removeTreeByName(path);
}

function removeTreeByName(path: str): Result<void, IoError> {
    const info = linkMetadata(path)?;
    if (info.kind != FileKind.Directory) { return removeFile(path); }
    const names = readDirectory(path)?;
    for (const name of &names) { removeTreeByName(&`${path}/${name}`)?; }
    return removeDirectory(path);
}

// Replaces an existing file at the target.
export function rename(from: str, to: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_rename(from.pointer, from.length, to.pointer, to.length) })?;
    return Ok();
}

// Give a file a second name on the same disk. Both are equal, and the contents
// stay until the last name is removed.
export function hardLink(from: str, to: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_link(to.pointer, to.length, from.pointer, from.length, false) })?;
    return Ok();
}

// Create a symbolic link at a path. A relative target counts from the
// directory of the link, and need not exist. Windows only allows this to
// administrators and in developer mode, and otherwise the result is
// `PermissionDenied`.
export function symbolicLink(target: str, path: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_link(path.pointer, path.length, target.pointer, target.length, true) })?;
    return Ok();
}

// The target of a symbolic link, as it was written.
export function readLink(path: str): Result<String, IoError> {
    let buffer: [u8; 4096] = [0; 4096];
    const length = checkStatus(unsafe { doom_rt_read_link(path.pointer, path.length, &mut buffer[0], 4096) })?;
    return String.fromUtf8(buffer[0..length as usize]).okOr(IoError.InvalidData);
}

// Whether two paths lead to the same file or directory, also through links.
export function isSameFile(path: str, other: str): Result<bool, IoError> {
    return Ok(checkStatus(unsafe { doom_rt_same_file(path.pointer, path.length, other.pointer, other.length) })? == 1);
}

// Copy file contents and return the number of bytes. `InvalidInput` when both
// paths lead to the same file, which would be empty afterwards.
export function copyFile(from: str, to: str): Result<u64, IoError> {
    let source = File.open(from)?;
    if (exists(to) && isSameFile(from, to)?) { return Err(IoError.InvalidInput); }
    let target = File.create(to)?;
    let chunk = Vector<u8>.new();
    let total: u64 = 0;
    while (true) {
        chunk.clear();
        const count = source.read(16384, &mut chunk)?;
        if (count == 0) { break; }
        target.write(&chunk)?;
        total += count as u64;
    }
    target.close()?;
    return Ok(total);
}

// Entry names in operating system order, without `.` and `..`. Names that are
// not valid Unicode are left out.
export function readDirectory(path: str): Result<Vector<String>, IoError> {
    let state = 0 as *mut void;
    checkStatus(unsafe { doom_rt_directory_open(path.pointer, path.length, &mut state) })?;
    let names = Vector<String>.new();
    let buffer: [u8; 1024] = [0; 1024];
    while (true) {
        const next = checkStatus(unsafe { doom_rt_directory_next(state, &mut buffer[0], 1024) });
        match (next) {
            Ok(length) => {
                if (length == 0) { break; }
                const name = String.fromUtf8(buffer[0..length as usize]);
                if (name != null) { names.push(name!); }
            },
            Err(error) => {
                unsafe { doom_rt_directory_close(state); }
                return Err(error);
            },
        }
    }
    unsafe { doom_rt_directory_close(state); }
    return Ok(names);
}

export struct WalkEntry {
    // Starts with the path that was given to `walkDirectory`.
    path: String;
    kind: FileKind;
    // 1 for entries of the directory itself.
    depth: usize;
}

// Everything inside of a directory, sorted by name, with directories before
// their contents. Symbolic links are listed, not followed. A directory that
// cannot be read gives an error, and the walk goes on after it.
export function walkDirectory(path: str): Walk {
    return Walk { pending: Vector.new(), open: Some((String.from(path), 0)) };
}

export struct Walk implements Iterator<Result<WalkEntry, IoError>> {
    // Paths that are still to come, the first one at the end.
    private pending: Vector<(String, usize)>;
    // A directory whose contents come next.
    private open: (String, usize) | null;

    // Leave out the contents of the directory that was returned last.
    function skipContents(self: &mut Walk): void { self.open = null; }

    function next(self: &mut Walk): Result<WalkEntry, IoError> | null {
        const open = self.open.take();
        if (open != null) {
            const (directory, depth) = open!;
            match (readDirectory(&directory)) {
                Ok(names) => {
                    let sorted = names;
                    sorted.asMutSlice().sortBy((left, right) => right.compare(left));
                    for (const name of &sorted) { self.pending.push((join(&directory, name), depth + 1)); }
                },
                Err(error) => { return Some(Err(error)); },
            }
        }
        const entry = self.pending.pop();
        if (entry == null) { return null; }
        const (path, depth) = entry!;
        match (linkMetadata(&path)) {
            Ok(info) => {
                if (info.kind == FileKind.Directory) { self.open = Some((path.clone(), depth)); }
                return Some(Ok(WalkEntry { path: path, kind: info.kind, depth: depth }));
            },
            Err(error) => { return Some(Err(error)); },
        }
    }
}

// Create an empty directory with a new name that only this user can open, in
// the place for temporary files. Remove it with `removeTree`.
export function createTemporaryDirectory(prefix: str): Result<String, IoError> {
    const base = environment("TMPDIR") ?? environment("TEMP") ?? String.from("/tmp");
    let random: [u8; 8] = [0; 8];
    secureBytes(&mut random)?;
    const path = join(&base, &`${prefix}${encode(&random)}`);
    checkStatus(unsafe { doom_rt_make_private_directory(path.asStr().pointer, path.length) })?;
    return Ok(path);
}

// Resolve symbolic links and relative parts of an existing path.
export function canonicalPath(path: str): Result<String, IoError> {
    let buffer: [u8; 4096] = [0; 4096];
    const length = checkStatus(unsafe { doom_rt_canonical(path.pointer, path.length, &mut buffer[0], 4096) })?;
    return String.fromUtf8(buffer[0..length as usize]).okOr(IoError.InvalidData);
}

export function currentDirectory(): Result<String, IoError> {
    let buffer: [u8; 4096] = [0; 4096];
    const length = checkStatus(unsafe { doom_rt_current_directory(&mut buffer[0], 4096) })?;
    return String.fromUtf8(buffer[0..length as usize]).okOr(IoError.InvalidData);
}

export function changeDirectory(path: str): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_change_directory(path.pointer, path.length) })?;
    return Ok();
}
