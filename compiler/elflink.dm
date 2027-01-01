// Puts object files together to a program for Linux, which the linker of the
// system does as well but takes longer for. What it cannot do is an error that
// names the reason, and the caller uses the linker of the system then. That
// one also explains mistakes such as missing functions.
import { DebugTables, TABLES } from "./dwarf.dm";
import { ObjectFile, Section } from "./assemble.dm";
import { get16, get32, get64, set32, set64, textAt } from "./linker.dm";
import { fillTo, put16, put32, put64 } from "./macho.dm";
import { truncate } from "std/core/intrinsics";
import { Processor } from "std/os";

// Parts of a program in the order of their addresses. `ThreadZero` and `Zero`
// take no space in the file.
// Unwinding tells debuggers how C functions use the stack.
enum Part { Code, Constants, Unwinding, Data, ThreadData, ThreadZero, Zero }

struct Piece {
    part: Part;
    // Empty for zeros.
    bytes: []u8;
    size: usize;
    align: usize;
    // Address, once it is known.
    place: usize;
}

struct Name {
    text: str;
    // Index of a piece, or `NOWHERE`.
    piece: u32;
    offset: usize;
    isGlobal: bool;
    isWeak: bool;
    isFunction: bool;
}

const NOWHERE: u32 = 0xFFFFFFFF;

// A place that needs the address of a name.
struct Use {
    piece: u32;
    at: u32;
    kind: u32;
    name: u32;
    addend: i64;
}

// What a name stands for in the end.
enum Target {
    Place(piece: u32, offset: usize),
    Import(index: u32),
    // An optional function that no library has.
    Missing,
}

struct Import {
    text: str;
    // The library, and its name for the version of the function.
    library: u32;
    version: str;
}

// A library of the system.
export struct SharedLibrary {
    bytes: Vector<u8>;
    path: String;
}

struct Library {
    bytes: []u8;
    name: str;
    symbols: usize;
    texts: usize;
    hashes: usize;
    versions: usize;
    definitions: usize;
    isUsed: bool;
}

function roundUp(value: usize, align: usize): usize { return (value + align - 1) / align * align; }

// The hash of names in libraries.
function shortHash(name: str): u32 {
    let hash: u32 = 5381;
    for (const byte of name.bytes()) { hash = truncate<u32, u64>(hash as u64 * 33 + *byte as u64); }
    return hash;
}

// The hash of names of versions.
function oldHash(name: str): u32 {
    let hash: u32 = 0;
    for (const byte of name.bytes()) {
        hash = ((hash & 0x0FFFFFFF) << 4) + *byte as u32;
        const high = hash & 0xF0000000;
        hash = (hash ^ high >> 24) & ~high;
    }
    return hash;
}

function openLibrary(file: &SharedLibrary): Result<Library, String> {
    const bytes: []u8 = &file.bytes;
    if (bytes.length < 64 || get32(bytes, 0) != 0x464C457F || bytes[4] != 2) { return Err(`the library '${file.path}'`); }
    let library = Library {
        bytes: bytes, name: "", symbols: 0, texts: 0, hashes: 0, versions: 0, definitions: 0, isUsed: false,
    };
    const headers = get64(bytes, 40) as usize;
    for (const n of 0..get16(bytes, 60) as usize) {
        const header = headers + n * 64;
        const (type, start) = (get32(bytes, header + 4), get64(bytes, header + 24) as usize);
        match (type) {
            11 => {
                library.symbols = start;
                library.texts = get64(bytes, headers + get32(bytes, header + 40) as usize * 64 + 24) as usize;
            },
            0x6FFFFFF6 => { library.hashes = start; },
            0x6FFFFFFF => { library.versions = start; },
            0x6FFFFFFD => { library.definitions = start; },
            _ => {},
        }
    }
    if (library.symbols == 0 || library.hashes == 0) { return Err(`the library '${file.path}' without a table of names`); }
    for (const n of 0..get16(bytes, 60) as usize) {
        const header = headers + n * 64;
        if (get32(bytes, header + 4) != 6) { continue; }
        const start = get64(bytes, header + 24) as usize;
        for (const k of 0..get64(bytes, header + 32) as usize / 16) {
            // The name that programs ask for.
            if (get64(bytes, start + k * 16) == 14) { library.name = textAt(bytes, library.texts + get64(bytes, start + k * 16 + 8) as usize, 256); }
        }
    }
    if (library.name.isEmpty()) { return Err(`the library '${file.path}' without a name`); }
    return Ok(library);
}

extend Library {
    // The version of a function that programs get, or an empty text when the
    // library has no versions. Null without such a function.
    function find(self: &Library, name: str, hash: u32): str | null {
        const bytes = self.bytes;
        const (buckets, first, words, shift) = (
            get32(bytes, self.hashes), get32(bytes, self.hashes + 4), get32(bytes, self.hashes + 8), get32(bytes, self.hashes + 12),
        );
        const filter = get64(bytes, self.hashes + 16 + (hash / 64 % words) as usize * 8);
        const mask = 1 as u64 << (hash % 64) as u64 | 1 as u64 << ((hash >> shift) % 64) as u64;
        if ((filter & mask) != mask) { return null; }
        const table = self.hashes + 16 + words as usize * 8;
        let symbol = get32(bytes, table + (hash % buckets) as usize * 4);
        if (symbol < first) { return null; }
        const chains = table + buckets as usize * 4;
        while (true) {
            const other = get32(bytes, chains + (symbol - first) as usize * 4);
            if ((other | 1) == (hash | 1)) {
                const entry = self.symbols + symbol as usize * 24;
                const version = self.versions == 0 ? 1 : get16(bytes, self.versions + symbol as usize * 2);
                // Versions from before have the highest bit.
                const isCurrent = version < 0x8000 && get16(bytes, entry + 6) != 0;
                if (isCurrent && textAt(bytes, self.texts + get32(bytes, entry) as usize, 256) == name) { return self.versionName(version); }
            }
            if ((other & 1) == 1) { return null; }
            symbol += 1;
        }
        return null;
    }

    private function versionName(self: &Library, number: u32): str {
        if (number < 2 || self.definitions == 0) { return ""; }
        let at = self.definitions;
        while (true) {
            if (get16(self.bytes, at + 4) == number) {
                const details = at + get32(self.bytes, at + 12) as usize;
                return textAt(self.bytes, self.texts + get32(self.bytes, details) as usize, 256);
            }
            const next = get32(self.bytes, at + 16) as usize;
            if (next == 0) { return ""; }
            at += next;
        }
        return "";
    }
}

struct Linker {
    debug: &DebugTables;
    isX64: bool;
    pieces: Vector<Piece>;
    names: Vector<Name>;
    uses: Vector<Use>;
    // Names that every file can use.
    known: Map<str, u32>;
    targets: Vector<Target>;
    libraries: Vector<Library>;
    imports: Vector<Import>;
    importNames: Map<str, u32>;
    // Which targets have a place for their address, by their key.
    slots: Map<u64, u32>;
    slotTargets: Vector<Target>;
    // Functions of libraries that code calls, and the slots of each.
    stubs: Map<u32, u32>;
    stubSlots: Vector<u32>;
    // Words that depend on where the system puts the program.
    fixups: usize;

    private function addPiece(self: &mut Linker, part: Part, bytes: []u8, size: usize, align: usize): u32 {
        self.pieces.push(Piece { part: part, bytes: bytes, size: size, align: align.max(1), place: 0 });
        return self.pieces.length as u32 - 1;
    }

    private function addName(self: &mut Linker, name: Name): Result<void, String> {
        const id = self.names.length as u32;
        if (name.isGlobal && name.piece != NOWHERE) {
            const other = self.known.get(name.text);
            const isFree = other == null || self.names[*other!].isWeak;
            if (!isFree && !name.isWeak) { return Err(`two definitions of '${name.text}'`); }
            if (isFree) { self.known.set(name.text, id); }
        }
        self.names.push(name);
        return Ok();
    }

    private function addProgram(self: &mut Linker, program: &ObjectFile): Result<void, String> {
        // Code of ARM refers to its own pages.
        const code = self.addPiece(Part.Code, &program.text, program.text.length, 4096);
        const data = self.addPiece(Part.Data, &program.data, program.data.length, 16);
        const zeros = self.addPiece(Part.Zero, [], program.zeroSize, 16);
        for (const symbol of &program.symbols) {
            const piece = match (symbol.section) { Text => code, Data => data, Zero => zeros, Elsewhere => NOWHERE };
            self.addName(Name {
                text: &symbol.name, piece: piece, offset: symbol.offset, isGlobal: symbol.isExported || piece == NOWHERE, isWeak: false,
                isFunction: symbol.section == Section.Text,
            })?;
        }
        for (const link of &program.textLinks) {
            // ARM needs two instructions for an address.
            const (first, second): (u32, u32) = match (link.kind) {
                Call => self.isX64 ? (4, 0) : (283, 0),
                Address => self.isX64 ? (2, 0) : (275, 277),
                Loaded => self.isX64 ? (42, 0) : (311, 312),
            };
            const addend = link.addend as i64 - (self.isX64 ? 4 : 0);
            self.uses.push(Use { piece: code, at: link.at, kind: first, name: link.symbol, addend: addend });
            if (second != 0) { self.uses.push(Use { piece: code, at: link.at + 4, kind: second, name: link.symbol, addend: addend }); }
        }
        const word: u32 = self.isX64 ? 1 : 257;
        for (const link of &program.dataLinks) {
            self.uses.push(Use { piece: data, at: link.at, kind: word, name: link.symbol, addend: link.addend as i64 });
        }
        return Ok();
    }

    private function addObject(self: &mut Linker, bytes: []u8): Result<void, String> {
        if (bytes.length < 64 || get32(bytes, 0) != 0x464C457F || get16(bytes, 16) != 1) { return Err(String.from("a file of another kind")); }
        if (get16(bytes, 18) != (self.isX64 ? 62 : 183)) { return Err(String.from("an object file for another processor")); }
        const headers = get64(bytes, 40) as usize;
        const count = get16(bytes, 60) as usize;
        const texts = get64(bytes, headers + get16(bytes, 62) as usize * 64 + 24) as usize;
        let pieces = Vector<u32>.new();
        for (const n of 0..count) {
            const header = headers + n * 64;
            const (type, flags) = (get32(bytes, header + 4), get64(bytes, header + 8));
            const (start, size) = (get64(bytes, header + 24) as usize, get64(bytes, header + 32) as usize);
            const name = textAt(bytes, texts + get32(bytes, header) as usize, 128);
            if (name == ".eh_frame" && !self.debug.isEmpty()) {
                pieces.push(self.addPiece(Part.Unwinding, bytes[start..start + size], size, 8));
                continue;
            }
            const isIgnored = name == ".eh_frame" || name.startsWith(".note") || type != 1 && type != 8 && (flags & 2) == 0;
            if ((flags & 2) == 0 || isIgnored) { pieces.push(NOWHERE); continue; }
            if (type != 1 && type != 8) { return Err(`the section '${name}'`); }
            const isZero = type == 8;
            const part = (flags & 0x400) != 0 ? (isZero ? Part.ThreadZero : Part.ThreadData)
                : isZero ? Part.Zero : (flags & 1) != 0 ? Part.Data : (flags & 4) != 0 ? Part.Code : Part.Constants;
            const contents: []u8 = isZero ? [] : bytes[start..start + size];
            pieces.push(self.addPiece(part, contents, size, get64(bytes, header + 48) as usize));
        }
        const base = self.names.length as u32;
        for (const n of 0..count) {
            const header = headers + n * 64;
            if (get32(bytes, header + 4) != 2) { continue; }
            const start = get64(bytes, header + 24) as usize;
            const names = get64(bytes, headers + get32(bytes, header + 40) as usize * 64 + 24) as usize;
            for (const k of 0..get64(bytes, header + 32) as usize / 24) {
                const entry = start + k * 24;
                const (info, section) = (bytes[entry + 4] as u32, get16(bytes, entry + 6));
                const text = textAt(bytes, names + get32(bytes, entry) as usize, 256);
                if (section >= 0xFF00 && (info & 15) != 4) { return Err(`the symbol '${text}'`); }
                const piece = section == 0 || section >= 0xFF00 ? NOWHERE : pieces[section];
                self.addName(Name {
                    text: text, piece: piece, offset: get64(bytes, entry + 8) as usize, isGlobal: info >> 4 != 0, isWeak: info >> 4 == 2,
                    isFunction: (info & 15) == 2,
                })?;
            }
        }
        for (const n of 0..count) {
            const header = headers + n * 64;
            if (get32(bytes, header + 4) != 4) { continue; }
            const piece = pieces[get32(bytes, header + 44)];
            if (piece == NOWHERE) { continue; }
            const start = get64(bytes, header + 24) as usize;
            for (const k of 0..get64(bytes, header + 32) as usize / 24) {
                const entry = start + k * 24;
                self.uses.push(Use {
                    piece: piece, at: get32(bytes, entry), kind: get32(bytes, entry + 8), name: base + get32(bytes, entry + 12),
                    addend: truncate<i64, u64>(get64(bytes, entry + 16)),
                });
            }
        }
        return Ok();
    }

    // Names

    private function import_(self: &mut Linker, text: str): u32 | null {
        const known = self.importNames.get(text);
        if (known != null) { return *known!; }
        const hash = shortHash(text);
        for (const n of 0..self.libraries.length) {
            const version = self.libraries[n].find(text, hash);
            if (version == null) { continue; }
            self.libraries[n].isUsed = true;
            self.imports.push(Import { text: text, library: n as u32, version: version! });
            const id = self.imports.length as u32 - 1;
            self.importNames.set(text, id);
            return id;
        }
        return null;
    }

    private function resolveNames(self: &mut Linker): Result<void, String> {
        for (const n of 0..self.names.length) {
            const name = self.names[n];
            if (name.piece != NOWHERE && !name.isGlobal) { self.targets.push(Target.Place(name.piece, name.offset)); continue; }
            const known = self.known.get(name.text);
            if (known != null) {
                const definition = self.names[*known!];
                self.targets.push(Target.Place(definition.piece, definition.offset));
                continue;
            }
            // The first entry of every file and names of files are empty.
            if (name.text.isEmpty() || !name.isGlobal) { self.targets.push(Target.Missing); continue; }
            const id = self.import_(name.text);
            if (id == null && !name.isWeak) { return Err(`the missing function '${name.text}'`); }
            self.targets.push(id == null ? Target.Missing : Target.Import(id!));
        }
        return Ok();
    }

    // The place for the address of something.
    private function slot(self: &mut Linker, target: Target): u32 {
        const key = match (target) {
            Place(piece, offset) => piece as u64 << 32 | offset as u64,
            Import(index) => 0xFFFFFFFE00000000 | index as u64,
            Missing => 0xFFFFFFFF00000000,
        };
        const known = self.slots.get(key);
        if (known != null) { return *known!; }
        self.slotTargets.push(target);
        const id = self.slotTargets.length as u32 - 1;
        self.slots.set(key, id);
        return id;
    }

    private function stub(self: &mut Linker, index: u32): u32 {
        const known = self.stubs.get(index);
        if (known != null) { return *known!; }
        const slot = self.slot(Target.Import(index));
        self.stubSlots.push(slot);
        const id = self.stubSlots.length as u32 - 1;
        self.stubs.set(index, id);
        return id;
    }

    // Find out what has to exist before anything gets an address.
    private function survey(self: &mut Linker): Result<void, String> {
        for (const n of 0..self.uses.length) {
            const use = self.uses[n];
            const target = self.targets[use.name];
            const isPlace = match (target) { Place(_, _) => true, _ => false };
            match (use.kind) {
                9 | 41 | 42 | 311 | 312 => { self.slot(target); },
                1 | 257 => {
                    const isConstant = match (self.pieces[use.piece].part) { Code | Constants => true, _ => false };
                    if (isConstant) { return Err(String.from("an address in memory that cannot change")); }
                    self.fixups += 1;
                },
                4 | 282 | 283 => {
                    match (target) {
                        Import(index) => { self.stub(index); },
                        Missing => { return Err(`a call of the missing function '${self.names[use.name].text}'`); },
                        Place(_, _) => {},
                    }
                },
                2 | 23 | 261 | 275 | 277 | 278 | 284 | 285 | 286 | 299 | 549 | 550 | 551 => {
                    if (!isPlace) { return Err(`the variable '${self.names[use.name].text}' of a library`); }
                },
                _ => { return Err(`the relocation ${use.kind}`); },
            }
        }
        return Ok();
    }
}

// The values that `write` needs in several places.
struct Plan {
    page: usize;
    // Where the addresses of other functions are, and the code that jumps there.
    slots: usize;
    stubs: usize;
    stubSize: usize;
    threads: usize;
    threadSize: usize;
    threadAlign: usize;
}

// An address with the distance to a name that a library defines.
function dynamicEntry(out: &mut Vector<u8>, at: usize, symbol: u32, kind: u32, addend: u64): void {
    put64(out, at as u64);
    put64(out, symbol as u64 << 32 | kind as u64);
    put64(out, addend);
}

extend Linker {
    private function addressOf(self: &Linker, target: Target): usize {
        return match (target) { Place(piece, offset) => self.pieces[piece].place + offset, _ => 0 };
    }

    private function write(self: &mut Linker, interpreter: str): Result<Vector<u8>, String> {
        const start = self.known.get("main");
        if (start == null) { return Err(String.from("a program without a start")); }
        const entry = self.names[*start!];
        const run = self.import_("__libc_start_main");
        if (run == null) { return Err(String.from("a C library without '__libc_start_main'")); }
        const runSlot = self.slot(Target.Import(run!));
        const runStub = self.stub(run!);

        // Tables for the loader of the system. Each one begins with an entry
        // that means nothing.
        let texts = Vector<u8>.from([0]);
        const addText = (texts: &mut Vector<u8>, text: str): u32 => {
            const at = texts.length as u32;
            texts.append(text.bytes());
            texts.push(0);
            return at;
        };
        let (symbols, versions, needs) = (Vector<u8>.new(), Vector<u8>.new(), Vector<u8>.new());
        symbols.resize(24, 0);
        put16(&mut versions, 0);
        let numbers = Map<(u32, str), u32>.new();
        let libraryNames = Vector<u32>.new();
        let needCount: u32 = 0;
        for (const n of 0..self.libraries.length) {
            const library = &self.libraries[n];
            if (!library.isUsed) { continue; }
            const name = addText(&mut texts, library.name);
            libraryNames.push(name);
            let own = Vector<str>.new();
            for (const item of &self.imports) {
                if (item.library == n as u32 && !item.version.isEmpty() && !own.contains(&item.version)) { own.push(item.version); }
            }
            if (own.isEmpty()) { continue; }
            needCount += 1;
            put16(&mut needs, 1);
            put16(&mut needs, own.length as u32);
            put32(&mut needs, name);
            put32(&mut needs, 16);
            // Distance to the next library, which the last one sets to zero.
            put32(&mut needs, 16 + own.length as u32 * 16);
            for (const k of 0..own.length) {
                const number = numbers.length as u32 + 2;
                numbers.set((n as u32, own[k]), number);
                put32(&mut needs, oldHash(own[k]));
                put16(&mut needs, 0);
                put16(&mut needs, number);
                put32(&mut needs, addText(&mut texts, own[k]));
                put32(&mut needs, k + 1 == own.length ? 0 : 16);
            }
        }
        if (needCount > 0) {
            // Find the last library again.
            let at: usize = 0;
            for (const _ of 1..needCount) { at += get32(&needs, at + 12) as usize; }
            set32(&mut needs, at + 12, 0);
        }
        for (const item of &self.imports) {
            put32(&mut symbols, addText(&mut texts, item.text));
            symbols.push(0x10);
            symbols.push(0);
            put16(&mut symbols, 0);
            put64(&mut symbols, 0);
            put64(&mut symbols, 0);
            put16(&mut versions, *(numbers.get((item.library, item.version)) ?? &1));
        }
        // No function of this program is for libraries, so nothing is found.
        let hashes = Vector<u8>.new();
        for (const value of [1, self.imports.length as u32 + 1, 0]) { put32(&mut hashes, *value); }
        for (const _ of 0..self.imports.length + 1) { put32(&mut hashes, 0); }

        const fixupCount = self.fixups + self.slotTargets.length;
        // ARM has systems with pages of three sizes.
        let plan = Plan {
            page: self.isX64 ? 4096 : 65536, slots: 0, stubs: 0, stubSize: self.isX64 ? 8 : 16, threads: 0, threadSize: 0, threadAlign: 1,
        };

        // The first segment: headers, tables, constants, and code.
        const HEADERS: usize = 64 + 7 * 56;
        let end = HEADERS;
        const interpreterAt = end;
        end = roundUp(end + interpreter.length + 1, 8);
        const symbolsAt = end;
        end = roundUp(end + symbols.length, 8);
        const textsAt = end;
        end = roundUp(end + texts.length, 8);
        const versionsAt = end;
        end = roundUp(end + versions.length, 8);
        const needsAt = end;
        end = roundUp(end + needs.length, 8);
        const hashesAt = end;
        end = roundUp(end + hashes.length, 8);
        const fixupsAt = end;
        end += fixupCount * 24;
        end = self.place(Part.Constants, end);
        end = self.place(Part.Unwinding, roundUp(end, 8));
        end = self.place(Part.Code, end);
        plan.stubs = roundUp(end, 16);
        const startAt = plan.stubs + self.stubSlots.length * plan.stubSize;
        const codeEnd = startAt + 64;

        // The second one can change: a list for the loader, addresses, and data.
        // It continues in the file where the first one ends.
        const dataStart = roundUp(codeEnd, 16) + plan.page;
        const shift = plan.page;
        const listAt = dataStart;
        const listSize: usize = (libraryNames.length + 14) * 16;
        plan.slots = listAt + listSize;
        end = plan.slots + self.slotTargets.length * 8;
        for (const piece of &self.pieces) {
            if (piece.part == Part.ThreadData || piece.part == Part.ThreadZero) { plan.threadAlign = plan.threadAlign.max(piece.align); }
        }
        end = self.place(Part.Data, end);
        plan.threads = roundUp(end, plan.threadAlign);
        const threadDataEnd = self.place(Part.ThreadData, plan.threads);
        const dataEnd = threadDataEnd;
        plan.threadSize = self.place(Part.ThreadZero, threadDataEnd) - plan.threads;
        const zeroStart = roundUp(dataEnd, 64);
        const zeroEnd = self.place(Part.Zero, zeroStart);

        let out = Vector<u8>.withCapacity(dataEnd - shift + 4096);
        out.resize(dataEnd - shift, 0);
        const copyTo = (out: &mut Vector<u8>, at: usize, bytes: []u8): void => { out[at..at + bytes.length].copyFrom(bytes); };
        copyTo(&mut out, interpreterAt, interpreter.bytes());
        for (const (at, table) of [(symbolsAt, &symbols), (textsAt, &texts), (versionsAt, &versions), (needsAt, &needs), (hashesAt, &hashes)]) {
            copyTo(&mut out, *at, *table);
        }
        for (const piece of &self.pieces) {
            if (piece.bytes.isEmpty()) { continue; }
            const isLow = piece.part <= Part.Unwinding;
            copyTo(&mut out, isLow ? piece.place : piece.place - shift, piece.bytes);
        }

        let fixups = Vector<u8>.withCapacity(fixupCount * 24);
        const (relative, direct, named): (u32, u32, u32) = self.isX64 ? (8, 6, 1) : (1027, 1025, 257);
        for (const n of 0..self.slotTargets.length) {
            const at = plan.slots + n * 8;
            match (self.slotTargets[n]) {
                Place(piece, offset) => { dynamicEntry(&mut fixups, at, 0, relative, (self.pieces[piece].place + offset) as u64); },
                Import(index) => { dynamicEntry(&mut fixups, at, index + 1, direct, 0); },
                Missing => { dynamicEntry(&mut fixups, at, 0, 0, 0); },
            }
        }
        for (const n of 0..self.uses.length) {
            const use = self.uses[n];
            const piece = &self.pieces[use.piece];
            const at = piece.place + use.at as usize;
            const target = self.targets[use.name];
            if (use.kind == 1 || use.kind == 257) {
                match (target) {
                    Place(_, _) => { dynamicEntry(&mut fixups, at, 0, relative, (self.addressOf(target) as i64 + use.addend) as u64); },
                    Import(index) => { dynamicEntry(&mut fixups, at, index + 1, named, truncate<u64, i64>(use.addend)); },
                    Missing => { dynamicEntry(&mut fixups, at, 0, 0, 0); },
                }
                continue;
            }
            const isLow = piece.part <= Part.Unwinding;
            self.complete(&mut out, isLow ? at : at - shift, at, use, target, &plan)?;
        }
        copyTo(&mut out, fixupsAt, &fixups);
        self.writeStubs(&mut out, &plan);
        const startCode = self.startCode(startAt, self.addressOf(Target.Place(entry.piece, entry.offset)), plan.slots + runSlot as usize * 8,
            plan.stubs + runStub as usize * plan.stubSize);
        copyTo(&mut out, startAt, &startCode);

        // The list for the loader.
        let list = Vector<u8>.new();
        for (const name of &libraryNames) {
            put64(&mut list, 1);
            put64(&mut list, *name as u64);
        }
        for (const (tag, value) of [
            (4, hashesAt), (5, textsAt), (6, symbolsAt), (10, texts.length), (11, 24), (7, fixupsAt), (8, fixupCount * 24), (9, 24),
            (0x6FFFFFF0, versionsAt), (0x6FFFFFFE, needsAt), (0x6FFFFFFF, needCount as usize), (0x6FFFFFFB, 0x08000001),
        ] as [(u64, usize); 12]) {
            if (needCount == 0 && *tag >= 0x6FFFFFF0 && *tag != 0x6FFFFFFB) { continue; }
            put64(&mut list, *tag);
            put64(&mut list, *value as u64);
        }
        copyTo(&mut out, listAt - shift, &list);

        // Headers
        let head = Vector<u8>.withCapacity(HEADERS);
        head.append(&[0x7F as u8, 'E' as u8, 'L' as u8, 'F' as u8, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        put16(&mut head, 3);
        put16(&mut head, self.isX64 ? 62 : 183);
        put32(&mut head, 1);
        put64(&mut head, startAt as u64);
        put64(&mut head, 64);
        // The place of the sections follows at the end.
        put64(&mut head, 0);
        put32(&mut head, 0);
        for (const value of [64, 56, 7, 64, SECTION_COUNT, SECTION_COUNT - 1]) { put16(&mut head, *value); }
        for (const (type, rights, at, place, fileSize, size, align) of [
            (6, 4, 64, 64, 7 * 56, 7 * 56, 8),
            (3, 4, interpreterAt, interpreterAt, interpreter.length + 1, interpreter.length + 1, 1),
            (1, 5, 0, 0, codeEnd, codeEnd, plan.page),
            (1, 6, dataStart - shift, dataStart, dataEnd - dataStart, zeroEnd - dataStart, plan.page),
            (2, 6, listAt - shift, listAt, listSize, listSize, 8),
            (7, 4, plan.threads - shift, plan.threads, threadDataEnd - plan.threads, plan.threadSize, plan.threadAlign),
            // The stack holds no code.
            (0x6474E551, 6, 0, 0, 0, 0, 16),
        ] as [(u32, u32, usize, usize, usize, usize, usize); 7]) {
            put32(&mut head, *type);
            put32(&mut head, *rights);
            for (const value of [*at, *place, *place, *fileSize, *size, *align]) { put64(&mut head, *value as u64); }
        }
        copyTo(&mut out, 0, &head);
        const lowest = self.lowest(Part.Code, plan.stubs);
        self.writeSections(
            &mut out, (lowest, codeEnd), (plan.slots, dataEnd), (zeroStart, zeroEnd), (symbolsAt, symbols.length), (textsAt, texts.length),
            (listAt, listSize), shift,
        );
        self.writeTables(&mut out);
        return Ok(out);
    }

    // Give addresses to all pieces of a part, and return its end.
    private function place(self: &mut Linker, part: Part, start: usize): usize {
        let end = start;
        for (const piece of &mut self.pieces) {
            if (piece.part != part) { continue; }
            piece.place = roundUp(end, piece.align);
            end = piece.place + piece.size;
        }
        return end;
    }

    private function lowest(self: &Linker, part: Part, other: usize): usize {
        let result = other;
        for (const piece of &self.pieces) { if (piece.part == part) { result = result.min(piece.place); } }
        return result;
    }

    // Fill in a place in the code.
    private function complete(
        self: &Linker, out: &mut Vector<u8>, position: usize, at: usize, use: Use, target: Target, plan: &Plan,
    ): Result<void, String> {
        let to = self.addressOf(target) as i64 + use.addend;
        match (use.kind) {
            9 | 41 | 42 => { to = self.slotAddress(target, plan) as i64 + use.addend; },
            311 | 312 => { to = self.slotAddress(target, plan) as i64; },
            4 | 282 | 283 => {
                match (target) {
                    Import(index) => { to = (plan.stubs + *self.stubs.get(index)! as usize * plan.stubSize) as i64 + (self.isX64 ? use.addend : 0); },
                    _ => {},
                }
            },
            _ => {},
        }
        const distance = to - at as i64;
        const low = (truncate<u64, i64>(to) & 4095) as u32;
        match (use.kind) {
            2 | 4 | 9 | 41 | 42 | 261 => {
                if (distance > 0x7FFFFFFF || distance < -0x7FFFFFFF) { return Err(String.from("a program with more than two gigabytes")); }
                set32(out, position, truncate<u32, i64>(distance));
            },
            23 => {
                // Variables of threads end at the address that the register holds.
                const size = roundUp(plan.threadSize, plan.threadAlign);
                set32(out, position, truncate<u32, i64>(to - (plan.threads + size) as i64));
            },
            282 | 283 => {
                if (distance >= 134217728 || distance < -134217728) { return Err(String.from("more than 128 megabytes of code")); }
                change(out, position, 0x03FFFFFF, truncate<u32, i64>(distance >> 2) & 0x03FFFFFF);
            },
            275 | 311 => {
                const pages = (to >> 12) - (at as i64 >> 12);
                if (pages >= 1048576 || pages < -1048576) { return Err(String.from("a program with more than four gigabytes")); }
                const bits = truncate<u32, i64>(pages);
                change(out, position, 0x60FFFFE0, (bits & 3) << 29 | (bits >> 2 & 0x7FFFF) << 5);
            },
            277 | 278 => { change(out, position, 0x003FFC00, low << 10); },
            284 => { change(out, position, 0x003FFC00, low / 2 << 10); },
            285 => { change(out, position, 0x003FFC00, low / 4 << 10); },
            286 | 312 => { change(out, position, 0x003FFC00, low / 8 << 10); },
            299 => { change(out, position, 0x003FFC00, low / 16 << 10); },
            549 | 550 | 551 => {
                // They start behind two words of the system.
                const offset = (to - plan.threads as i64) as usize + roundUp(16, plan.threadAlign);
                change(out, position, 0x003FFC00, (use.kind == 549 ? offset / 4096 : offset % 4096) as u32 << 10);
            },
            _ => {},
        }
        return Ok();
    }

    private function slotAddress(self: &Linker, target: Target, plan: &Plan): usize {
        const key = match (target) {
            Place(piece, offset) => piece as u64 << 32 | offset as u64,
            Import(index) => 0xFFFFFFFE00000000 | index as u64,
            Missing => 0xFFFFFFFF00000000,
        };
        return plan.slots + *self.slots.get(key)! as usize * 8;
    }

    // Short functions that jump to those of libraries.
    private function writeStubs(self: &Linker, out: &mut Vector<u8>, plan: &Plan): void {
        for (const n of 0..self.stubSlots.length) {
            const at = plan.stubs + n * plan.stubSize;
            const slot = plan.slots + self.stubSlots[n] as usize * 8;
            if (self.isX64) {
                // jmp [rip + distance]
                out[at] = 0xFF;
                out[at + 1] = 0x25;
                set32(out, at + 2, (slot - at - 6) as u32);
                continue;
            }
            // adrp x16, slot; ldr x17, [x16, slot]; br x17
            const pages = (slot / 4096 - at / 4096) as u32;
            set32(out, at, 0x90000010 | (pages & 3) << 29 | (pages >> 2) << 5);
            set32(out, at + 4, 0xF9400211 | (slot % 4096 / 8) as u32 << 10);
            set32(out, at + 8, 0xD61F0220);
        }
    }

    // The first code that runs. It gives `main` and what the system put on the
    // stack to the C library.
    private function startCode(self: &Linker, at: usize, main: usize, slot: usize, stub: usize): Vector<u8> {
        let out = Vector<u8>.new();
        if (self.isX64) {
            // xor ebp, ebp; mov r9, rdx; pop rsi; mov rdx, rsp; and rsp, -16;
            // push rax; push rsp; xor r8d, r8d; xor ecx, ecx; lea rdi, main
            out.append(&[
                0x31 as u8, 0xED, 0x49, 0x89, 0xD1, 0x5E, 0x48, 0x89, 0xE2, 0x48, 0x83, 0xE4, 0xF0, 0x50, 0x54, 0x45, 0x31, 0xC0, 0x31, 0xC9, 0x48, 0x8D, 0x3D,
            ]);
            const afterMain = at + out.length + 4;
            put32(&mut out, truncate<u32, i64>(main as i64 - afterMain as i64));
            // call [rip + distance]; hlt
            out.append(&[0xFF as u8, 0x15]);
            const afterCall = at + out.length + 4;
            put32(&mut out, (slot - afterCall) as u32);
            out.push(0xF4);
            return out;
        }
        // The seventh instruction below counts from its own page.
        const pages = truncate<u32, i64>((main / 4096) as i64 - ((at + 24) / 4096) as i64);
        for (const code of [
            // mov x29, 0; mov x30, 0; mov x5, x0; ldr x1, [sp]; add x2, sp, 8; mov x6, sp
            0xD280001D, 0xD280001E, 0xAA0003E5, 0xF94003E1, 0x910023E2, 0x910003E6,
            0x90000000 | (pages & 3) << 29 | (pages >> 2 & 0x7FFFF) << 5, 0x91000000 | (main % 4096) as u32 << 10,
            // mov x3, 0; mov x4, 0
            0xD2800003, 0xD2800004,
        ]) { put32(&mut out, *code); }
        const distance = stub as i64 - (at + out.length) as i64;
        put32(&mut out, 0x94000000 | truncate<u32, i64>(distance >> 2) & 0x03FFFFFF);
        put32(&mut out, 0xD4200000);
        return out;
    }

    // Names for debuggers and other tools. The system does not need them.
    private function writeSections(
        self: &Linker, out: &mut Vector<u8>, code: (usize, usize), data: (usize, usize), zeros: (usize, usize),
        dynamicSymbols: (usize, usize), dynamicTexts: (usize, usize), list: (usize, usize), shift: usize,
    ): void {
        let (symbols, texts) = (Vector<u8>.withCapacity(self.names.length * 24), Vector<u8>.from([0]));
        symbols.resize(24, 0);
        for (const name of &self.names) {
            if (name.piece == NOWHERE || name.text.isEmpty() || name.text.startsWith(".") || name.text.startsWith("$")) { continue; }
            const piece = &self.pieces[name.piece];
            const section: u32 = match (piece.part) { Code => 1, Constants | Unwinding | ThreadData | ThreadZero => 0, Data => 2, Zero => 3 };
            if (section == 0) { continue; }
            put32(&mut symbols, texts.length as u32);
            // Debuggers should find the function with this name in the source.
            texts.append((!self.debug.isEmpty() && name.text == "main" ? "doom_main" : name.text).bytes());
            texts.push(0);
            symbols.push(name.isFunction ? 2 : 1);
            symbols.push(0);
            put16(&mut symbols, section);
            put64(&mut symbols, (piece.place + name.offset) as u64);
            put64(&mut symbols, 0);
        }
        fillTo(out, 8);
        const symbolsAt = out.length;
        out.append(&symbols);
        const textsAt = out.length;
        out.append(&texts);
        const namesAt = out.length;
        const names = "\0.text\0.data\0.bss\0.symtab\0.strtab\0.shstrtab\0.dynsym\0.dynstr\0.dynamic\0";
        out.append(names.bytes());
        fillTo(out, 8);
        const headers = out.length;
        set64(out, 40, headers as u64);
        const count = (symbols.length / 24) as u32;
        for (const (name, type, flags, place, at, size, link, info, align, entry) of [
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
            (1, 1, 6, code.0, code.0, code.1 - code.0, 0, 0, 16, 0),
            (7, 1, 3, data.0, data.0 - shift, data.1 - data.0, 0, 0, 16, 0),
            (13, 8, 3, zeros.0, data.1 - shift, zeros.1 - zeros.0, 0, 0, 16, 0),
            (18, 2, 0, 0, symbolsAt, symbols.length, 5, count, 8, 24),
            (26, 3, 0, 0, textsAt, texts.length, 0, 0, 1, 0),
            (44, 11, 2, dynamicSymbols.0, dynamicSymbols.0, dynamicSymbols.1, 7, 1, 8, 24),
            (52, 3, 2, dynamicTexts.0, dynamicTexts.0, dynamicTexts.1, 0, 0, 1, 0),
            (60, 6, 3, list.0, list.0 - shift, list.1, 7, 0, 8, 16),
            (34, 3, 0, 0, namesAt, names.length, 0, 0, 1, 0),
        ] as [(u32, u32, usize, usize, usize, usize, u32, u32, usize, usize); 10]) {
            put32(out, *name);
            put32(out, *type);
            for (const value of [*flags, *place, *at, *size]) { put64(out, *value as u64); }
            put32(out, *link);
            put32(out, *info);
            put64(out, *align as u64);
            put64(out, *entry as u64);
        }
    }

    // Append the tables for debuggers with their headers and names.
    private function writeTables(self: &Linker, out: &mut Vector<u8>): void {
        if (self.debug.isEmpty()) { return; }
        const headersAt = get64(out, 40) as usize;
        let headers = Vector<u8>.from(out[headersAt..headersAt + SECTION_COUNT as usize * 64]);
        out.truncate(headersAt);
        // The names move, because more of them follow.
        const last = (SECTION_COUNT as usize - 1) * 64;
        const namesAt = get64(&headers, last + 24) as usize;
        let names = Vector<u8>.from(out[namesAt..namesAt + get64(&headers, last + 32) as usize]);
        const [text, data, zeros] = [self.pieces[0].place as u64, self.pieces[1].place as u64, self.pieces[2].place as u64];
        let first: usize = 0;
        let end: usize = 0;
        for (const piece of &self.pieces) {
            if (piece.part != Part.Unwinding) { continue; }
            first = end == 0 ? piece.place : first;
            end = piece.place + piece.size;
        }
        let count = SECTION_COUNT as usize + TABLES.length;
        if (end > 0) {
            count += 1;
            put32(&mut headers, names.length as u32);
            put32(&mut headers, 1);
            for (const value of [2, first as u64, first as u64, (end - first) as u64, 0, 8, 0]) { put64(&mut headers, *value); }
            names.append(".eh_frame\0".bytes());
        }
        for (const n of 0..TABLES.length) {
            const bytes = self.debug.placed(n, text, data, zeros);
            put32(&mut headers, names.length as u32);
            put32(&mut headers, 1);
            for (const value of [0, 0, out.length as u64, bytes.length as u64, 0, 1, 0]) { put64(&mut headers, *value); }
            names.append(`.debug_${TABLES[n]}\0`.bytes());
            out.append(&bytes);
        }
        set64(&mut headers, last + 24, out.length as u64);
        set64(&mut headers, last + 32, names.length as u64);
        out.append(&names);
        fillTo(out, 8);
        const at = out.length as u64;
        set64(out, 40, at);
        out[60] = count as u8;
        out.append(&headers);
    }
}

const SECTION_COUNT: u32 = 10;

// Replace some bits of an instruction.
function change(out: []mut u8, at: usize, mask: u32, bits: u32): void {
    set32(out, at, get32(out, at) & ~mask | bits);
}

// Make a program. `interpreter` is the path of the loader of the system.
export function linkForLinux(
    program: &ObjectFile, objects: &Vector<Vector<u8>>, libraries: &Vector<SharedLibrary>, interpreter: str, processor: Processor,
): Result<Vector<u8>, String> {
    let linker = Linker {
        isX64: processor == Processor.X86_64, pieces: Vector.new(), names: Vector.new(), uses: Vector.new(), known: Map.new(),
        targets: Vector.new(), libraries: Vector.new(), imports: Vector.new(), importNames: Map.new(), slots: Map.new(),
        slotTargets: Vector.new(), stubs: Map.new(), stubSlots: Vector.new(), fixups: 0, debug: &program.debug,
    };
    for (const library of libraries) { linker.libraries.push(openLibrary(library)?); }
    linker.addProgram(program)?;
    for (const bytes of objects) { linker.addObject(bytes)?; }
    linker.resolveNames()?;
    linker.survey()?;
    return linker.write(interpreter);
}
