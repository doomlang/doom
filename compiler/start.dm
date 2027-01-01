// Starts programs inside a process that exists. macOS checks every new file
// with code when it runs for the first time, which takes longer than building
// a small program. `doom run` therefore starts `doom` once more, and that
// process loads the program into its memory as a JIT compiler would.
import { BASE, get16, get32, get64, PAGE_SIZE, set32, set64, SIGNED_SIZE, SYSTEM, textAt } from "./linker.dm";
import { printProblem } from "./terminal.dm";
import { CString } from "std/c";
import { bitCast, maxValue, mutSliceFrom, pointerAdd, pointerRead, pointerWrite, sliceFrom } from "std/core/intrinsics";
import { readBytes } from "std/fs";
import { Library } from "std/library";
import { allocate } from "std/memory";
import { args, exit } from "std/process";

// The first argument of a process that only starts a program.
export const START: str = "@start";

// What the system does for the variables of threads in other programs. The
// argument describes a variable: this function, a number for the storage of
// all threads, and the distance of the variable. Only x0, x16, and x17 may
// change. It reads the storage of the thread where pthread_getspecific does,
// and when there is none, it saves the other registers and calls `prepare`.
const FIND_VARIABLE: [u32; 66] = [
    0xF9400410, 0xD53BD071, 0x927DF231, 0xF8707A31, 0xB4000091, 0xF9400810, 0x8B100220, 0xD65F03C0, 0xA9BF7BFD, 0x910003FD,
    0xD10A03FF, 0xA9000BE1, 0xA90113E3, 0xA9021BE5, 0xA90323E7, 0xA9042BE9, 0xA90533EB, 0xA9063BED, 0xF9003BEF, 0xAD0407E0,
    0xAD050FE2, 0xAD0617E4, 0xAD071FE6, 0xAD0827E8, 0xAD092FEA, 0xAD0A37EC, 0xAD0B3FEE, 0xAD0C47F0, 0xAD0D4FF2, 0xAD0E57F4,
    0xAD0F5FF6, 0xAD1067F8, 0xAD116FFA, 0xAD1277FC, 0xAD137FFE, 0x58000421, 0x580003D0, 0xD63F0200, 0xA9400BE1, 0xA94113E3,
    0xA9421BE5, 0xA94323E7, 0xA9442BE9, 0xA94533EB, 0xA9463BED, 0xF9403BEF, 0xAD4407E0, 0xAD450FE2, 0xAD4617E4, 0xAD471FE6,
    0xAD4827E8, 0xAD492FEA, 0xAD4A37EC, 0xAD4B3FEE, 0xAD4C47F0, 0xAD4D4FF2, 0xAD4E57F4, 0xAD4F5FF6, 0xAD5067F8, 0xAD516FFA,
    0xAD5277FC, 0xAD537FFE, 0x910003BF, 0xA8C17BFD, 0xD65F03C0, 0xD503201F,
];
// Two addresses follow these instructions: `prepare` and its second argument.
const LITERALS: usize = 264;

// What `prepare` needs to know about a program.
struct ThreadStorage {
    key: usize;
    start: *const u8;
    length: usize;
    allocate: extern "C" (usize) => *mut u8;
    remember: extern "C" (usize, *const void) => i32;
}

// Give the current thread its own copy of the variables.
extern "C" function prepare(descriptor: *const usize, storage: *const ThreadStorage): *mut u8 {
    unsafe {
        const known = &*storage;
        const own = known.allocate(known.length);
        mutSliceFrom(own, known.length).copyFrom(sliceFrom(known.start, known.length));
        const _ = known.remember(known.key, own as *const void);
        return pointerAdd(own, pointerRead(descriptor as *const [usize; 3])[2]);
    }
}

// Programs ask for the path of their file, which is not the one of `doom`.
extern "C" function tellPath(to: *mut u8, size: *mut u32): i32 {
    const path = args()[1].clone();
    const length = path.length + 1;
    unsafe {
        const room = pointerRead(size) as usize;
        pointerWrite(size, length as u32);
        if (room < length) { return -1; }
        const out = mutSliceFrom(to, length);
        out[..path.length].copyFrom(path.bytes());
        out[path.length] = 0;
    }
    return 0;
}

// Parts of a program from our own linker. The one of the system arranges
// programs differently, and uses more libraries.
struct Parts {
    dataStart: usize;
    dataEnd: usize;
    size: usize;
    entry: usize;
    fixups: usize;
    // Where the descriptions of thread variables and their first values are.
    variables: (usize, usize);
    storage: (usize, usize);
}

function partsOf(bytes: []u8): Parts | null {
    if (bytes.length < SIGNED_SIZE || get32(bytes, 0) != 0xFEEDFACF || get32(bytes, 16) != COMMANDS) { return null; }
    let parts = Parts { dataStart: 0, dataEnd: 0, size: 0, entry: 0, fixups: 0, variables: (0, 0), storage: (0, 0) };
    let (at, segments) = (32 as usize, 0);
    for (const _ of 0..COMMANDS) {
        const (command, size) = (get32(bytes, at), get32(bytes, at + 4) as usize);
        if (command == 0x19) {
            segments += 1;
            if (segments == 3) {
                parts.dataStart = get64(bytes, at + 40) as usize;
                parts.dataEnd = parts.dataStart + get64(bytes, at + 48) as usize;
                parts.size = parts.dataStart + get64(bytes, at + 32) as usize;
                for (const n of 0..get32(bytes, at + 64) as usize) {
                    const header = bytes[at + 72 + n * 80..at + 152 + n * 80];
                    const start = (get64(header, 32) - BASE) as usize;
                    const end = start + get64(header, 40) as usize;
                    const kind = get32(header, 64) & 255;
                    if (kind == 0x13) { parts.variables = (start, end); }
                    if (kind == 0x11 || kind == 0x12) { parts.storage = (parts.storage.0 == 0 ? start : parts.storage.0, end); }
                }
            }
        }
        if (command == 0x80000034) { parts.fixups = get32(bytes, at + 8) as usize; }
        if (command == 0x80000028) { parts.entry = get64(bytes, at + 8) as usize; }
        at += size;
    }
    return segments == 4 && parts.fixups == parts.dataEnd && parts.entry != 0 ? Some(parts) : null;
}

// Commands in a program from our own linker.
const COMMANDS: u32 = 13;

type Main = extern "C" (i32, *const usize, *const usize) => i32;

// Load a program and find its main function, or null if only the system can
// start it.
unsafe function load(system: &Library, bytes: []u8): Main | null {
    const parts = partsOf(bytes)?;
    const reserve = system.symbol<extern "C" (usize, usize, i32, i32, i32, i64) => usize>("mmap")?;
    const protect = system.symbol<extern "C" (usize, usize, i32) => i32>("mprotect")?;
    const refresh = system.symbol<extern "C" (usize, usize) => void>("sys_icache_invalidate")?;
    const createKey = system.symbol<extern "C" (*mut usize, usize) => i32>("pthread_key_create")?;
    // Memory for reading and writing that belongs to this process.
    const start = reserve(0, parts.size, 3, 0x1002, -1, 0);
    if (start == maxValue<usize>()) { return null; }
    const memory = mutSliceFrom(start as *mut u8, parts.size);
    memory[..parts.dataEnd].copyFrom(bytes[..parts.dataEnd]);

    // The head of the file has no use here, its place is free.
    for (const n of 0..FIND_VARIABLE.length) { set32(memory, n * 4, FIND_VARIABLE[n]); }
    let imports = Vector<usize>.new();
    const ownPath: extern "C" (*mut u8, *mut u32) => i32 = tellPath;
    const list = parts.fixups + get32(bytes, parts.fixups + 8) as usize;
    const names = parts.fixups + get32(bytes, parts.fixups + 12) as usize;
    for (const n of 0..get32(bytes, parts.fixups + 16) as usize) {
        const entry = get32(bytes, list + n * 4);
        const name = textAt(bytes, names + (entry >> 9) as usize, bytes.length);
        const found = match (name) {
            "__tlv_bootstrap" => start,
            "__NSGetExecutablePath" => ownPath as usize,
            _ => system.symbol<usize>(name.stripPrefix("_") ?? name) ?? 0,
        };
        if (found == 0 && (entry & 1 << 8) == 0) { return null; }
        imports.push(found);
    }

    // The places of each page that hold addresses form a chain.
    const chains = parts.fixups + 32 + 24;
    for (const page of 0..get16(bytes, chains + 20) as usize) {
        const first = get16(bytes, chains + 22 + page * 2);
        if (first == 0xFFFF) { continue; }
        let at = parts.dataStart + page * PAGE_SIZE + first as usize;
        while (true) {
            const word = get64(memory, at);
            const target = word & 0xFFFFFFFFF;
            set64(memory, at, (word >> 63 == 1 ? imports[(target & 0xFFFFFF) as usize] : start + (target - BASE) as usize) as u64);
            const step = (word >> 51 & 0xFFF) as usize;
            if (step == 0) { break; }
            at += step * 4;
        }
    }

    const (first, last) = parts.storage;
    if (first != last) {
        const release = system.symbol<usize>("free")?;
        let key: usize = 0;
        if (createKey(&mut key, release) != 0) { return null; }
        const storage = allocate<ThreadStorage>(1);
        pointerWrite(storage, ThreadStorage {
            key: key, start: (start + first) as *const u8, length: last - first, allocate: system.symbol<extern "C" (usize) => *mut u8>("malloc")?,
            remember: system.symbol<extern "C" (usize, *const void) => i32>("pthread_setspecific")?,
        });
        for (const at of (parts.variables.0..parts.variables.1).stepBy(24)) { set64(memory, at + 8, key as u64); }
        const helper: extern "C" (*const usize, *const ThreadStorage) => *mut u8 = prepare;
        set64(memory, LITERALS, helper as usize as u64);
        set64(memory, LITERALS + 8, storage as usize as u64);
    }
    // From here on, the code cannot be changed.
    if (protect(start, parts.dataStart, 5) != 0) { return null; }
    refresh(start, parts.dataStart);
    return bitCast<usize, Main>(start + parts.entry);
}

// Become the program of the second argument.
export function startProgram(words: []String): never {
    const path = &words[1];
    let texts = Vector<CString>.new();
    for (const word of words[1..]) { texts.push(CString.from(word) ?? CString.from("")!); }
    let pointers = texts.iterate().map((text) => text.pointer() as usize).collect();
    pointers.push(0);
    const system = Library.open(SYSTEM).ok();
    const bytes = readBytes(path).ok();
    if (system != null && bytes != null) {
        unsafe {
            const main = load(&system!, &bytes!);
            if (main != null) { exit(main!(words.length as i32 - 1, &pointers[0], &pointers[0])); }
            const become = system!.symbol<extern "C" (usize, *const usize) => i32>("execv");
            if (become != null) { const _ = become!(pointers[0], &pointers[0]); }
        }
    }
    printProblem(`cannot start ${path}`);
    exit(1);
}
