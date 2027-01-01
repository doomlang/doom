// Puts object files together to a program for macOS, which the linker of the
// system does as well but takes longer for. What it cannot do is an error that
// names the reason, and the caller uses the linker of the system then. That
// one also explains mistakes such as missing functions.
import { LinkKind } from "./native.dm";
import { ObjectFile } from "./assemble.dm";
import { DebugTables, TABLES, unwindFramed, unwindPlain } from "./dwarf.dm";
import {
    ADDEND, BRANCH, fillTo, LOADED_PAGE, LOADED_PAGE_OFFSET, PAGE, PAGE_OFFSET, put16, put32, put64, putName, UNSIGNED, VARIABLE_PAGE, VARIABLE_PAGE_OFFSET,
} from "./macho.dm";
import { strFrom, truncate } from "std/core/intrinsics";
import { isUtf8 } from "std/core/text";
import { Processor, processor } from "std/os";
import { Sha256 } from "std/hash";
import { Library } from "std/library";
import { replace } from "std/memory";
import { parallelMap } from "std/thread";

// Programs start here. Everything else is counted from this address.
export const BASE: u64 = 0x100000000;
// Segments start at pages of the processor, signatures use smaller ones.
export const PAGE_SIZE: usize = 16384;
export const SIGNED_SIZE: usize = 4096;
// Pages that one task hashes.
const GROUP: usize = 64;
// The first names of a program stand for its sections.
const FIRST_NAME: usize = 3;
// Places in code for x86-64, where one instruction holds the whole distance:
// to something, to its address after loading that, and to its address in a
// table.
const NEAR: u32 = 16;
const NEAR_LOADED: u32 = 17;
const NEAR_ADDRESS: u32 = 18;
// The same numbers mean other things in object files.
const KINDS_X64: [u32; 10] = [UNSIGNED, NEAR, BRANCH, NEAR_LOADED, NEAR_ADDRESS, NOWHERE, NEAR, NEAR, NEAR, NEAR_LOADED];
// Everything in a signature before the name.
const SIGNATURE_HEADER: usize = 20 + 88;
export const SYSTEM: str = "/usr/lib/libSystem.B.dylib";
const LOADER: str = "/usr/lib/dyld";

// Sections of a program in the order of their addresses. Those since
// `ThreadZero` take no space in the file.
enum Part { Code, Stubs, Constants, Texts, Addresses, Tables, Data, ThreadVariables, ThreadData, ThreadZero, Zero }

const PARTS: usize = 11;

struct PartName {
    section: str;
    segment: str;
    flags: u32;
}

const NAMES: [PartName; 11] = [
    PartName { section: "__text", segment: "__TEXT", flags: 0x80000400 },
    PartName { section: "__stubs", segment: "__TEXT", flags: 0x80000408 },
    PartName { section: "__const", segment: "__TEXT", flags: 0 },
    PartName { section: "__cstring", segment: "__TEXT", flags: 2 },
    PartName { section: "__got", segment: "__DATA", flags: 6 },
    PartName { section: "__const", segment: "__DATA", flags: 0 },
    PartName { section: "__data", segment: "__DATA", flags: 0 },
    PartName { section: "__thread_vars", segment: "__DATA", flags: 0x13 },
    PartName { section: "__thread_data", segment: "__DATA", flags: 0x11 },
    PartName { section: "__thread_bss", segment: "__DATA", flags: 0x12 },
    PartName { section: "__bss", segment: "__DATA", flags: 1 },
];

struct Piece {
    part: Part;
    // Empty for zeros.
    bytes: []u8;
    size: usize;
    align: usize;
    // Distance from the start of the program.
    place: usize;
}

struct Name {
    text: str;
    // Index of a piece, or `NOWHERE`.
    piece: u32;
    offset: usize;
    isExported: bool;
    isOptional: bool;
    // Index of an import, or `NOWHERE`.
    source: u32;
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

struct Import {
    text: str;
    isOptional: bool;
    stub: u32;
    address: u32;
}

// A word in the data that the system fills in when the program starts.
struct Fixup {
    at: usize;
    // Distance from the start of the program, or an import.
    target: usize;
    source: u32;
}

export function get16(bytes: []u8, at: usize): u32 {
    return bytes[at] as u32 | bytes[at + 1] as u32 << 8;
}

export function get32(bytes: []u8, at: usize): u32 {
    return get16(bytes, at) | get16(bytes, at + 2) << 16;
}

export function get64(bytes: []u8, at: usize): u64 {
    return get32(bytes, at) as u64 | get32(bytes, at + 4) as u64 << 32;
}

export function textAt(bytes: []u8, at: usize, limit: usize): str {
    let end = at;
    while (end < at + limit && bytes[end] != 0) { end += 1; }
    return isUtf8(bytes[at..end]) ? unsafe { strFrom(bytes[at..].pointer, end - at) } : "";
}

export function set32(out: []mut u8, at: usize, value: u32): void {
    for (const n of 0..4 as usize) { out[at + n] = (value >> (n * 8) as u32 & 255) as u8; }
}

export function set64(out: []mut u8, at: usize, value: u64): void {
    set32(out, at, (value & 0xFFFFFFFF) as u32);
    set32(out, at + 4, (value >> 32) as u32);
}

export function roundUp(value: usize, align: usize): usize {
    return (value + align - 1) / align * align;
}

// Where the contents of a section belong. Null drops it.
function partOf(segment: str, section: str, flags: u32): Result<Part | null, String> {
    // Only debuggers and exceptions of C++ read these.
    if (segment == "__LD" || segment == "__DWARF" || section == "__eh_frame") { return Ok(null); }
    return match (flags & 255) {
        0 if (segment == "__TEXT") => Ok(Some(section == "__text" ? Part.Code : Part.Constants)),
        0 if (segment == "__DATA" && (section == "__data" || section == "__const")) => Ok(Some(section == "__data" ? Part.Data : Part.Tables)),
        1 => Ok(Some(Part.Zero)),
        2 | 3 | 4 | 14 => Ok(Some(Part.Constants)),
        0x11 => Ok(Some(Part.ThreadData)),
        0x12 => Ok(Some(Part.ThreadZero)),
        0x13 => Ok(Some(Part.ThreadVariables)),
        _ => Err(`a section ${segment},${section}`),
    };
}

// How a C function uses the stack, as its compiler describes it.
struct Compact {
    piece: u32;
    offset: usize;
    size: u32;
    encoding: u32;
}

struct Linker {
    isX64: bool;
    compacts: Vector<Compact>;
    debug: &DebugTables;
    pieces: Vector<Piece>;
    names: Vector<Name>;
    uses: Vector<Use>;
    imports: Vector<Import>;
    // Names that every file can use.
    shared: Map<str, u32>;
    // Distance of every section from the start of the program.
    starts: [usize; 11];
    ends: [usize; 11];
    fixups: Vector<Fixup>;
    out: Vector<u8>;

    private function stubSize(self: &Linker): usize { return self.isX64 ? 6 : 12; }

    private function processorNumber(self: &Linker): u32 { return self.isX64 ? 0x01000007 : 0x0100000C; }

    private function addName(self: &mut Linker, name: Name): Result<void, String> {
        if (name.isExported && name.piece != NOWHERE) {
            if (self.shared.has(name.text)) { return Err(`two definitions of ${name.text}`); }
            self.shared.set(name.text, self.names.length as u32);
        }
        self.names.push(name);
        return Ok();
    }

    // The program itself, which was never written to a file.
    private function addProgram(self: &mut Linker, file: &ObjectFile): Result<void, String> {
        // Code refers to its own pages, so it has to start at a page.
        self.pieces.push(Piece { part: Part.Code, bytes: &file.text, size: file.text.length, align: SIGNED_SIZE, place: 0 });
        self.pieces.push(Piece { part: Part.Data, bytes: &file.data, size: file.data.length, align: 16, place: 0 });
        self.pieces.push(Piece { part: Part.Zero, bytes: [], size: file.zeroSize, align: 16, place: 0 });
        for (const symbol of &file.symbols) {
            const piece = match (symbol.section) { Text => 0 as u32, Data => 1, Zero => 2, Elsewhere => NOWHERE };
            self.addName(Name { text: &symbol.name, piece: piece, offset: symbol.offset, isExported: symbol.isExported, isOptional: false, source: NOWHERE })?;
        }
        for (const link of &file.textLinks) {
            const (at, name, addend) = (link.at, link.symbol, link.addend as i64);
            if (link.kind == LinkKind.Call || self.isX64) {
                const kind = match (link.kind) { Call => BRANCH, Loaded => NEAR_LOADED, Address => NEAR };
                self.uses.push(Use { piece: 0, at: at, kind: kind, name: name, addend: addend });
                continue;
            }
            const (page, offset) = link.kind == LinkKind.Loaded ? (LOADED_PAGE, LOADED_PAGE_OFFSET) : (PAGE, PAGE_OFFSET);
            self.uses.push(Use { piece: 0, at: at, kind: page, name: name, addend: addend });
            self.uses.push(Use { piece: 0, at: at + 4, kind: offset, name: name, addend: addend });
        }
        for (const link of &file.dataLinks) {
            self.uses.push(Use { piece: 1, at: link.at, kind: UNSIGNED, name: link.symbol, addend: link.addend as i64 });
        }
        return Ok();
    }

    // An object file of a C compiler.
    private function addObject(self: &mut Linker, bytes: []u8): Result<void, String> {
        if (bytes.length < 32 || get32(bytes, 0) != 0xFEEDFACF || get32(bytes, 4) != self.processorNumber() || get32(bytes, 12) != 1) {
            return Err(String.from("an object file of another kind"));
        }
        // Pieces by the number of their section, with the address in the file.
        let places = Vector<(u32, u64)>.new();
        // Relocations: a piece, the place in the file, how many, and the address
        // of the section in the file.
        let tables = Vector<(u32, usize, usize, u64)>.new();
        const firstName = self.names.length as u32;
        let unwinding: ([]u8, usize, usize) = (bytes[0..0], 0, 0);
        let at: usize = 32;
        for (const _ of 0..get32(bytes, 16)) {
            const (command, size) = (get32(bytes, at), get32(bytes, at + 4) as usize);
            if (command == 0x19) {
                for (const n of 0..get32(bytes, at + 64) as usize) {
                    const header = bytes[at + 72 + n * 80..at + 152 + n * 80];
                    const (section, segment) = (textAt(header, 0, 16), textAt(header, 16, 16));
                    const flags = get32(header, 64);
                    const part = partOf(segment, section, flags)?;
                    const length = get64(header, 40) as usize;
                    const start = get32(header, 48) as usize;
                    places.push((part == null ? NOWHERE : self.pieces.length as u32, get64(header, 32)));
                    if (section == "__compact_unwind" && !self.debug.isEmpty()) {
                        unwinding = (bytes[start..start + length], get32(header, 56) as usize, get32(header, 60) as usize);
                    }
                    if (part == null) { continue; }
                    const isZero = part! == Part.Zero || part! == Part.ThreadZero;
                    tables.push((self.pieces.length as u32, get32(header, 56) as usize, get32(header, 60) as usize, get64(header, 32)));
                    self.pieces.push(Piece {
                        part: part!, bytes: isZero ? [] : bytes[start..start + length], size: length,
                        align: (1 as usize << get32(header, 52) as usize).max(part! == Part.ThreadVariables ? 8 : 1), place: 0,
                    });
                }
            } else if (command == 2) {
                const (symbols, count, texts) = (get32(bytes, at + 8) as usize, get32(bytes, at + 12) as usize, get32(bytes, at + 16) as usize);
                for (const n of 0..count) {
                    const entry = bytes[symbols + n * 16..symbols + n * 16 + 16];
                    const text = textAt(bytes, texts + get32(entry, 0) as usize, bytes.length);
                    const (type, section, notes, value) = (entry[4], entry[5] as usize, get16(entry, 6), get64(entry, 8));
                    const isExported = (type & 1) != 0;
                    const kind = type & 0x0E;
                    if (kind == 0 && value == 0) {
                        self.addName(Name { text: text, piece: NOWHERE, offset: 0, isExported: true, isOptional: (notes & 0x40) != 0, source: NOWHERE })?;
                        continue;
                    }
                    if ((type & 0xE0) != 0 || kind != 0x0E || (notes & 0x80) != 0) { return Err(`the kind of ${text}`); }
                    const (piece, start) = places[section - 1];
                    const offset = (value - start) as usize;
                    // What was dropped has no name either.
                    self.addName(Name {
                        text: piece == NOWHERE ? "" : text, piece: piece, offset: offset, isExported: isExported && piece != NOWHERE, isOptional: false,
                        source: NOWHERE,
                    })?;
                }
            }
            at += size;
        }
        // Entries start with the address of a function.
        for (const n of 0..unwinding.2) {
            const (at, info) = (get32(bytes, unwinding.1 + n * 8) as usize, get32(bytes, unwinding.1 + n * 8 + 4));
            if (at % 32 != 0) { continue; }
            const number = info & 0xFFFFFF;
            const address = get64(unwinding.0, at);
            let (piece, offset) = (NOWHERE, 0 as usize);
            if ((info & 1 << 27) != 0) {
                const name = &self.names[firstName + number];
                (piece, offset) = (name.piece, name.offset + address as usize);
            } else {
                piece = places[number as usize - 1].0;
                offset = (address - places[number as usize - 1].1) as usize;
            }
            if (piece == NOWHERE) { continue; }
            self.compacts.push(Compact { piece: piece, offset: offset, size: get32(unwinding.0, at + 8), encoding: get32(unwinding.0, at + 12) });
        }
        for (const table of &tables) {
            let addend: i64 = 0;
            for (const n of 0..table.2) {
                const place = table.1 + n * 8;
                const (where, info) = (get32(bytes, place), get32(bytes, place + 4));
                const (kind, number, isSymbol) = (info >> 28, info & 0xFFFFFF, (info & 1 << 27) != 0);
                if (kind == ADDEND) {
                    addend = number as i64 - (number >= 0x800000 ? 0x1000000 : 0);
                    continue;
                }
                let name = firstName + number;
                if (self.isX64 && kind != UNSIGNED) {
                    const near = kind < 10 ? KINDS_X64[kind] : NOWHERE;
                    if (near == NOWHERE || !isSymbol && near != NEAR) { return Err(`relocation ${kind}`); }
                    // The instruction already contains a distance.
                    addend = truncate<i32, u32>(get32(self.pieces[table.0].bytes, where as usize)) as i64;
                    if (!isSymbol) {
                        const (piece, start) = places[number as usize - 1];
                        name = self.names.length as u32;
                        addend += table.3 as i64 + where as i64 + 4 - start as i64;
                        self.addName(Name { text: "", piece: piece, offset: 0, isExported: false, isOptional: false, source: NOWHERE })?;
                    }
                    self.uses.push(Use { piece: table.0, at: where, kind: near, name: name, addend: addend });
                    addend = 0;
                    continue;
                }
                if (kind == UNSIGNED) {
                    if ((info >> 25 & 3) != 3) { return Err(String.from("a short address")); }
                    addend = truncate<i64, u64>(get64(self.pieces[table.0].bytes, where as usize));
                    if (!isSymbol) {
                        // The word holds an address in the file itself.
                        const (piece, start) = places[number as usize - 1];
                        name = self.names.length as u32;
                        addend -= start as i64;
                        self.addName(Name { text: "", piece: piece, offset: 0, isExported: false, isOptional: false, source: NOWHERE })?;
                    }
                } else if (!isSymbol || kind != BRANCH && (kind < PAGE || kind > VARIABLE_PAGE_OFFSET || kind == 7)) {
                    return Err(`relocation ${kind}`);
                }
                self.uses.push(Use { piece: table.0, at: where, kind: kind, name: name, addend: addend });
                addend = 0;
            }
        }
        return Ok();
    }

    // Find the names that other files and the system define.
    private function resolve(self: &mut Linker, system: &Library): Result<void, String> {
        let known = Map<str, u32>.new();
        for (const n of 0..self.names.length) {
            const text = self.names[n].text;
            if (self.names[n].piece != NOWHERE || text.isEmpty()) { continue; }
            const target = self.shared.get(text);
            if (target != null) {
                const (piece, offset) = (self.names[*target!].piece, self.names[*target!].offset);
                self.names[n].piece = piece;
                self.names[n].offset = offset;
                continue;
            }
            const before = known.get(text);
            if (before != null) {
                self.names[n].source = *before!;
                continue;
            }
            const isOptional = self.names[n].isOptional;
            // Some functions have other variants for Intel processors, which the
            // library of this processor does not list.
            const name = text.stripPrefix("_") ?? text;
            const shared = self.isX64 && processor() != Processor.X86_64 ? name.split("$").next() ?? name : name;
            const found = unsafe { system.symbol<*mut void>(shared) };
            if (found == null && !isOptional) { return Err(`no definition of ${text}`); }
            self.names[n].source = self.imports.length as u32;
            known.set(text, self.imports.length as u32);
            self.imports.push(Import { text: text, isOptional: isOptional, stub: NOWHERE, address: NOWHERE });
        }
        return Ok();
    }

    // Decide where everything goes.
    private function arrange(self: &mut Linker): void {
        let (stubs, addresses) = (0 as u32, 0 as u32);
        for (const use of &self.uses) {
            const source = self.names[use.name].source;
            if (source == NOWHERE || use.kind == UNSIGNED) { continue; }
            const entry = &mut self.imports[source];
            if (entry.address == NOWHERE) {
                entry.address = addresses;
                addresses += 1;
            }
            if (use.kind == BRANCH && entry.stub == NOWHERE) {
                entry.stub = stubs;
                stubs += 1;
            }
        }
        // The commands fit into the first page that gets a signature.
        let place = SIGNED_SIZE;
        for (const part of 0..PARTS) {
            if (part == Part.Addresses as usize) { place = roundUp(place, PAGE_SIZE); }
            // The system copies the variables of threads in one go.
            place = roundUp(place, 16);
            let isFirst = true;
            self.starts[part] = place;
            for (const piece of &mut self.pieces) {
                if (piece.part as usize != part || piece.size == 0) { continue; }
                place = roundUp(place, piece.align);
                if (isFirst) { self.starts[part] = place; }
                isFirst = false;
                piece.place = place;
                place += piece.size;
            }
            if (part == Part.Stubs as usize) { place += stubs as usize * self.stubSize(); }
            if (part == Part.Addresses as usize) { place += addresses as usize * 8; }
            self.ends[part] = place;
        }
    }

    private function startOf(self: &Linker, part: Part): usize {
        return self.starts[part as usize];
    }

    private function isEmpty(self: &Linker, part: usize): bool {
        return self.starts[part] == self.ends[part];
    }

    private function copyPieces(self: &mut Linker): void {
        const size = self.ends[Part.ThreadData as usize];
        self.out.resize(size, 0);
        for (const piece of &self.pieces) {
            if (piece.bytes.isEmpty()) { continue; }
            (&mut self.out)[piece.place..piece.place + piece.size].copyFrom(piece.bytes);
        }
        for (const source of 0..self.imports.length) {
            const (stub, address) = (self.imports[source].stub, self.imports[source].address);
            if (address == NOWHERE) { continue; }
            const slot = self.startOf(Part.Addresses) + address as usize * 8;
            self.fixups.push(Fixup { at: slot, target: 0, source: source as u32 });
            if (stub == NOWHERE) { continue; }
            const at = self.startOf(Part.Stubs) + stub as usize * self.stubSize();
            if (self.isX64) {
                // jmp [rip + distance]
                self.out[at] = 0xFF;
                self.out[at + 1] = 0x25;
                set32(&mut self.out, at + 2, (slot - at - 6) as u32);
                continue;
            }
            // Load the address into x16 and jump to it.
            set32(&mut self.out, at, 0x90000010 | pageBits(at, slot));
            set32(&mut self.out, at + 4, 0xF9400210 | (slot & 4095) as u32 / 8 << 10);
            set32(&mut self.out, at + 8, 0xD61F0200);
        }
    }

    private function connect(self: &mut Linker): Result<void, String> {
        const variables = self.startOf(self.isEmpty(Part.ThreadData as usize) ? Part.ThreadZero : Part.ThreadData);
        const (stubs, addresses) = (self.startOf(Part.Stubs), self.startOf(Part.Addresses));
        const stubSize = self.stubSize();
        for (const use of &self.uses) {
            const piece = &self.pieces[use.piece];
            const at = piece.place + use.at as usize;
            const name = &self.names[use.name];
            if (name.source != NOWHERE) {
                const source = &self.imports[name.source];
                const isNear = use.kind == NEAR_LOADED || use.kind == NEAR_ADDRESS;
                if (use.addend != 0 && !isNear) { return Err(`a distance from ${source.text}`); }
                if (use.kind == UNSIGNED) {
                    self.fixups.push(Fixup { at: at, target: 0, source: name.source });
                } else if (isNear) {
                    near(&mut self.out, at, (addresses + source.address as usize * 8) as i64 + use.addend)?;
                } else if (use.kind == BRANCH && self.isX64) {
                    near(&mut self.out, at, (stubs + source.stub as usize * stubSize) as i64)?;
                } else if (use.kind == BRANCH) {
                    jump(&mut self.out, at, stubs + source.stub as usize * stubSize)?;
                } else if (use.kind == LOADED_PAGE || use.kind == LOADED_PAGE_OFFSET) {
                    completeAddress(&mut self.out, at, addresses + source.address as usize * 8, use.kind == LOADED_PAGE);
                } else {
                    return Err(`the address of ${source.text}`);
                }
                continue;
            }
            if (name.piece == NOWHERE) { return Err(`the place of ${name.text}`); }
            const target = &self.pieces[name.piece];
            const to = (target.place as i64 + name.offset as i64 + use.addend) as usize;
            if (use.kind == UNSIGNED) {
                if (piece.part == Part.ThreadVariables && (target.part == Part.ThreadData || target.part == Part.ThreadZero)) {
                    // Every thread has its own copy, so only the distance counts.
                    set64(&mut self.out, at, (to - variables) as u64);
                } else {
                    self.fixups.push(Fixup { at: at, target: to, source: NOWHERE });
                }
            } else if (self.isX64) {
                if (use.kind == NEAR_ADDRESS) { return Err(`the address of ${name.text} in a table`); }
                // The address is known, so there is nothing to load.
                if (use.kind == NEAR_LOADED) {
                    if (self.out[at - 2] != 0x8B) { return Err(`an unusual use of ${name.text}`); }
                    self.out[at - 2] = 0x8D;
                }
                near(&mut self.out, at, to as i64)?;
            } else if (use.kind == BRANCH) {
                jump(&mut self.out, at, to)?;
            } else {
                if (use.kind == LOADED_PAGE_OFFSET || use.kind == VARIABLE_PAGE_OFFSET) {
                    // The address is known, so there is nothing to load.
                    const code = get32(&self.out, at);
                    set32(&mut self.out, at, 0x91000000 | code & 1023);
                }
                completeAddress(&mut self.out, at, to, use.kind == PAGE || use.kind == LOADED_PAGE || use.kind == VARIABLE_PAGE);
            }
        }
        return Ok();
    }

    // Describe the words that the system fills in. Each of them holds the
    // distance to the next one on its page.
    private function chainFixups(self: &mut Linker): Vector<u8> {
        self.fixups.sortBy((a, b) => a.at.compare(&b.at));
        const start = self.startOf(Part.Addresses);
        const pages = roundUp(self.out.length - start, PAGE_SIZE) / PAGE_SIZE;
        let first = Vector<u32>.new();
        first.resize(pages, 0xFFFF);
        for (const n of 0..self.fixups.length) {
            const (at, target, source) = (self.fixups[n].at, self.fixups[n].target, self.fixups[n].source);
            const page = (at - start) / PAGE_SIZE;
            if (first[page] == 0xFFFF) { first[page] = ((at - start) % PAGE_SIZE) as u32; }
            const next = n + 1 < self.fixups.length ? self.fixups[n + 1].at : 0;
            const step = next != 0 && (next - start) / PAGE_SIZE == page ? (next - at) as u64 / 4 : 0;
            const value = source == NOWHERE ? BASE + target as u64 : 1 as u64 << 63 | source as u64;
            set64(&mut self.out, at, value | step << 51);
        }
        let names = Vector<u8>.from([0]);
        let imports = Vector<u8>.new();
        for (const source of &self.imports) {
            put32(&mut imports, 1 | (source.isOptional ? 1 << 8 : 0) | names.length as u32 << 9);
            names.append(source.text.bytes());
            names.push(0);
        }
        // Four segments or five, of which only the data has such words.
        const segmentSize = 22 + pages * 2;
        const importsAt = roundUp(32 + 24 + segmentSize, 8);
        let out = Vector<u8>.new();
        for (const value of [0, 32, importsAt as u32, (importsAt + imports.length) as u32, self.imports.length as u32, 1, 0, 0] as [u32; 8]) { put32(&mut out, *value); }
        for (const value of [self.debug.isEmpty() ? 4 : 5, 0, 0, pages == 0 ? 0 : 24, 0, 0] as [u32; 6]) { put32(&mut out, *value); }
        put32(&mut out, segmentSize as u32);
        // Words with 64 bits that hold addresses, in pages of this size.
        put32(&mut out, PAGE_SIZE as u32 | 2 << 16);
        put64(&mut out, start as u64);
        put32(&mut out, 0);
        put16(&mut out, pages as u32);
        for (const place of &first) { put16(&mut out, *place); }
        fillTo(&mut out, 8);
        out.append(&imports);
        out.append(&names);
        fillTo(&mut out, 8);
        return out;
    }

    // The symbols of functions and variables for debuggers and traces.
    private function listSymbols(self: &Linker): Listing {
        let numbers: [u8; 11] = [0; 11];
        let count: u8 = 0;
        for (const part of 0..PARTS) {
            if (self.isEmpty(part)) { continue; }
            count += 1;
            numbers[part] = count;
        }
        let list = Listing { entries: Vector.new(), names: Vector.from([0]), counts: [0; 3], sections: count as u32 };
        for (const group of 0..2 as usize) {
            for (const n of FIRST_NAME..self.names.length) {
                const name = &self.names[n];
                if (name.piece == NOWHERE || name.text.isEmpty() || name.isExported != (group == 1)) { continue; }
                // Other files only refer to it.
                if (name.isExported && *self.shared.get(name.text)! != n as u32) { continue; }
                if (name.text.startsWith("l")) { continue; }
                const piece = &self.pieces[name.piece];
                const address = BASE + (piece.place + name.offset) as u64;
                // Debuggers should find the function with this name in the source.
                list.add(!self.debug.isEmpty() && name.text == "_main" ? "_doom_main" : name.text, group == 1 ? 0x0F : 0x0E, numbers[piece.part as usize], 0, address);
                list.counts[group] += 1;
            }
        }
        for (const source of &self.imports) {
            list.add(source.text, 1, 0, 1 << 8 | (source.isOptional ? 0x40 : 0), 0);
            list.counts[2] += 1;
        }
        fillTo(&mut list.names, 8);
        return list;
    }

    // Which import belongs to each stub and each loaded address.
    private function listSlots(self: &Linker, firstImport: u32): Vector<u8> {
        const stubs = (self.ends[Part.Stubs as usize] - self.startOf(Part.Stubs)) / self.stubSize();
        const addresses = (self.ends[Part.Addresses as usize] - self.startOf(Part.Addresses)) / 8;
        let slots = Vector<u8>.new();
        slots.resize((stubs + addresses) * 4, 0);
        for (const n of 0..self.imports.length) {
            const (stub, address) = (self.imports[n].stub, self.imports[n].address);
            if (stub != NOWHERE) { set32(&mut slots, stub as usize * 4, firstImport + n as u32); }
            if (address != NOWHERE) { set32(&mut slots, (stubs + address as usize) * 4, firstImport + n as u32); }
        }
        fillTo(&mut slots, 8);
        return slots;
    }

    private function finish(self: &mut Linker, name: str): Result<Vector<u8>, String> {
        const main = self.shared.get("_main");
        if (main == null) { return Err(String.from("a missing main function")); }
        const (mainPiece, mainOffset) = (self.names[*main!].piece, self.names[*main!].offset);
        const entry = self.pieces[mainPiece].place + mainOffset;
        const dataStart = self.startOf(Part.Addresses);
        const fixups = self.chainFixups();
        fillTo(&mut self.out, PAGE_SIZE);
        const tablesStart = self.out.length;
        const tablesAt = roundUp(self.ends[PARTS - 1], PAGE_SIZE).max(tablesStart);
        // Tables for debuggers have a segment of their own.
        const tables = self.addTables();
        const tableCount: u32 = tables.isEmpty() ? 0 : tables.length as u32;
        const notesStart = self.out.length;
        const memoryEnd = tablesAt + (notesStart - tablesStart);

        const list = self.listSymbols();
        const slots = self.listSlots(list.counts[0] + list.counts[1]);
        const symbolsAt = notesStart + fixups.length;
        const slotsAt = symbolsAt + list.entries.length;
        const namesAt = slotsAt + slots.length;
        const signatureAt = roundUp(namesAt + list.names.length, 16);
        const pages = roundUp(signatureAt, SIGNED_SIZE) / SIGNED_SIZE;
        const signatureSize = roundUp(SIGNATURE_HEADER + name.length + 1 + pages * 32, 16);

        let head = Vector<u8>.new();
        // A program for 64-bit ARM that can be loaded to any address.
        const isDescribed = tableCount > 0;
        const headers = (isDescribed ? 5 : 4) * 72 + (list.sections + tableCount) * 80;
        for (const value of [0xFEEDFACF, self.processorNumber(), self.isX64 ? 3 : 0, 2, isDescribed ? 14 : 13, headers + 296, 0x00A00085, 0] as [u32; 8]) { put32(&mut head, *value); }
        putSegment(&mut head, "__PAGEZERO", (0, BASE as usize), (0, 0), 0, 0);
        const textCount = self.countSections(0, Part.Addresses as usize);
        putSegment(&mut head, "__TEXT", (BASE as usize, dataStart), (0, dataStart), 5, textCount);
        self.putSections(&mut head, 0, Part.Addresses as usize);
        putSegment(&mut head, "__DATA", (BASE as usize + dataStart, tablesAt - dataStart), (dataStart, tablesStart - dataStart), 3, list.sections - textCount);
        self.putSections(&mut head, Part.Addresses as usize, PARTS);
        if (isDescribed) {
            const size = notesStart - tablesStart;
            putSegment(&mut head, "__DWARF", (BASE as usize + tablesAt, size), (tablesStart, size), 1, tableCount);
            for (const (n, (start, length)) of tables.iterate().enumerate()) {
                putName(&mut head, &`__debug_${TABLES[n]}`);
                putName(&mut head, "__DWARF");
                put64(&mut head, BASE + (tablesAt + *start - tablesStart) as u64);
                put64(&mut head, *length as u64);
                // Only debuggers need it.
                for (const value of [*start as u32, 0, 0, 0, 0x02000000, 0, 0, 0] as [u32; 8]) { put32(&mut head, *value); }
            }
        }
        const notesSize = signatureAt + signatureSize - notesStart;
        putSegment(&mut head, "__LINKEDIT", (BASE as usize + memoryEnd, roundUp(notesSize, PAGE_SIZE)), (notesStart, notesSize), 1, 0);
        for (const value of [0x80000034, 16, notesStart as u32, fixups.length as u32] as [u32; 4]) { put32(&mut head, *value); }
        for (const value of [2, 24, symbolsAt as u32, list.entries.length as u32 / 16, namesAt as u32, list.names.length as u32] as [u32; 6]) { put32(&mut head, *value); }
        const (locals, others, foreign) = (list.counts[0], list.counts[1], list.counts[2]);
        for (const value of [0x0B, 80, 0, locals, locals, others, locals + others, foreign, 0, 0, 0, 0, 0, 0] as [u32; 14]) { put32(&mut head, *value); }
        for (const value of [slotsAt as u32, self.countSlots(), 0, 0, 0, 0] as [u32; 6]) { put32(&mut head, *value); }
        for (const value of [0x0E, 32, 12] as [u32; 3]) { put32(&mut head, *value); }
        head.append(LOADER.bytes());
        fillTo(&mut head, 8);
        const identityAt = head.length + 8;
        for (const value of [0x1B, 24, 0, 0, 0, 0] as [u32; 6]) { put32(&mut head, *value); }
        // macOS 11.0, with the behavior of 15.0. The list of addresses came to
        // Intel processors one version later.
        for (const value of [0x32, 24, 1, self.isX64 ? 0x000C0000 : 0x000B0000, 0x000F0000, 0] as [u32; 6]) { put32(&mut head, *value); }
        for (const value of [0x80000028, 24, entry as u32, 0, 0, 0] as [u32; 6]) { put32(&mut head, *value); }
        for (const value of [0x0C, 56, 24, 2, 0x00010000, 0x00010000] as [u32; 6]) { put32(&mut head, *value); }
        head.append(SYSTEM.bytes());
        head.push(0);
        fillTo(&mut head, 8);
        for (const value of [0x1D, 16, signatureAt as u32, signatureSize as u32] as [u32; 4]) { put32(&mut head, *value); }
        (&mut self.out)[0..head.length].copyFrom(&head);

        self.out.append(&fixups);
        self.out.append(&list.entries);
        self.out.append(&slots);
        self.out.append(&list.names);
        fillTo(&mut self.out, 16);
        self.sign(name, identityAt, dataStart, signatureSize);
        return Ok(replace(&mut self.out, Vector.new()));
    }

    // Append the tables for debuggers. Returns where each of them is.
    private function addTables(self: &mut Linker): Vector<(usize, usize)> {
        let out = Vector<(usize, usize)>.new();
        if (self.debug.isEmpty()) { return out; }
        const [text, data, zeros] = [BASE + self.pieces[0].place as u64, BASE + self.pieces[1].place as u64, BASE + self.pieces[2].place as u64];
        for (const n of 0..TABLES.length) {
            let bytes = self.debug.placed(n, text, data, zeros);
            if (TABLES[n] == "frame") { self.unwindC(&mut bytes); }
            out.push((self.out.length, bytes.length));
            self.out.append(&bytes);
        }
        fillTo(&mut self.out, PAGE_SIZE);
        return out;
    }

    // Translate what the C compiler wrote about its functions to the format of
    // the tables.
    private function unwindC(self: &Linker, out: &mut Vector<u8>): void {
        for (const item of &self.compacts) {
            const start = BASE + (self.pieces[item.piece].place + item.offset) as u64;
            const kind = item.encoding >> 24 & 15;
            if (self.isX64) {
                if (kind == 2) { unwindPlain(out, start, item.size, (item.encoding >> 16 & 255) * 8, true); }
                if (kind != 1) { continue; }
                // Up to five registers from a number of words below the frame.
                let saved = Vector<(u32, u32)>.new();
                const first = item.encoding >> 16 & 255;
                for (const n of 0..5 as u32) {
                    const register = item.encoding >> (n * 3) & 7;
                    if (register != 0) { saved.push((register == 1 ? 3 : register + 10, first + 2 - n)); }
                }
                unwindFramed(out, start, item.size, &saved, true);
                continue;
            }
            if (kind == 2) {
                // Without a frame, the stack moves by a fixed number of words.
                unwindPlain(out, start, item.size, (item.encoding >> 12 & 0xFFF) * 16, false);
            } else if (kind == 4) {
                // One bit for each saved pair: general registers from 19 on,
                // and vector registers from 8 on.
                let saved = Vector<(u32, u32)>.new();
                for (const pair of 0..9 as u32) {
                    if ((item.encoding >> (pair < 5 ? pair : pair + 3) & 1) == 0) { continue; }
                    const register = pair < 5 ? 19 + pair * 2 : 72 + (pair - 5) * 2;
                    for (const n of 0..2 as u32) { saved.push((register + n, saved.length as u32 + 3)); }
                }
                unwindFramed(out, start, item.size, &saved, false);
            }
        }
    }

    private function countSlots(self: &Linker): u32 {
        const stubs = (self.ends[Part.Stubs as usize] - self.startOf(Part.Stubs)) / self.stubSize();
        return (stubs + (self.ends[Part.Addresses as usize] - self.startOf(Part.Addresses)) / 8) as u32;
    }

    private function countSections(self: &Linker, from: usize, to: usize): u32 {
        return (from..to).filter((part) => !self.isEmpty(*part)).count() as u32;
    }

    private function putSections(self: &Linker, out: &mut Vector<u8>, from: usize, to: usize): void {
        for (const part of from..to) {
            if (self.isEmpty(part)) { continue; }
            const name = &NAMES[part];
            putName(out, name.section);
            putName(out, name.segment);
            put64(out, BASE + self.starts[part] as u64);
            put64(out, (self.ends[part] - self.starts[part]) as u64);
            const stubs = (self.ends[Part.Stubs as usize] - self.startOf(Part.Stubs)) as u32 / self.stubSize() as u32;
            const isStubs = part == Part.Stubs as usize;
            const inFile = part < Part.ThreadZero as usize;
            const align: u32 = part == 0 ? 12 : isStubs ? 2 : 4;
            for (const value of [inFile ? self.starts[part] as u32 : 0, align, 0, 0, name.flags] as [u32; 5]) { put32(out, *value); }
            put32(out, part == Part.Addresses as usize ? stubs : 0);
            put32(out, isStubs ? self.stubSize() as u32 : 0);
            put32(out, 0);
        }
    }

    // Processors from Apple only run programs with a signature. This one
    // names nobody, it only contains a hash of every page.
    private function sign(self: &mut Linker, name: str, identityAt: usize, textSize: usize, size: usize): void {
        const limit = self.out.length;
        const pages = roundUp(limit, SIGNED_SIZE) / SIGNED_SIZE;
        let groups = Vector<usize>.new();
        for (const n of 0..(pages + GROUP - 1) / GROUP) { groups.push(n * GROUP); }
        let hashes = Vector<u8>.withCapacity(pages * 32);
        {
            const contents: []u8 = &self.out;
            const parts = parallelMap(&groups, (first) => {
                let digests = Vector<u8>.withCapacity(GROUP * 32);
                for (const page of *first..(*first + GROUP).min(pages)) {
                    digests.append(&Sha256.digest(contents[page * SIGNED_SIZE..((page + 1) * SIGNED_SIZE).min(limit)]));
                }
                return digests;
            });
            for (const part of &parts) { hashes.append(part); }
        }
        // The identity depends on everything else, and the first page on it.
        const identity = Sha256.digest(&hashes);
        for (const n of 0..16 as usize) { self.out[identityAt + n] = identity[n]; }
        // Mark it as a random identity, which has no other meaning.
        self.out[identityAt + 6] = identity[6] & 15 | 0x40;
        self.out[identityAt + 8] = identity[8] & 63 | 0x80;
        const first = Sha256.digest(self.out[0..SIGNED_SIZE]);
        (&mut hashes)[0..32].copyFrom(&first);

        const out = &mut self.out;
        const length = SIGNATURE_HEADER + name.length + 1 + hashes.length;
        for (const value of [0xFADE0CC0, length as u32, 1, 0, 20] as [u32; 5]) { putBig(out, *value); }
        const names = SIGNATURE_HEADER - 20;
        for (const value of [0xFADE0C02, (length - 20) as u32, 0x20400, 0x20002, (names + name.length + 1) as u32, names as u32, 0, pages as u32, limit as u32] as [u32; 9]) { putBig(out, *value); }
        // Hashes with 32 bytes of SHA-256 for pages of 2^12 bytes.
        for (const value of [32, 2, 0, 12] as [u8; 4]) { out.push(*value); }
        // The last words are the segment with code and that this is a program.
        for (const value of [0, 0, 0, 0, 0, 0, 0, 0, 0, textSize as u32, 0, 1] as [u32; 12]) { putBig(out, *value); }
        out.append(name.bytes());
        out.push(0);
        out.append(&hashes);
        out.resize(limit + size, 0);
    }
}

struct Listing {
    entries: Vector<u8>;
    names: Vector<u8>;
    // Symbols of one file, of all files, and of the system.
    counts: [u32; 3];
    sections: u32;

    function add(self: &mut Listing, text: str, type: u8, section: u8, notes: u32, address: u64): void {
        put32(&mut self.entries, self.names.length as u32);
        self.entries.push(type);
        self.entries.push(section);
        put16(&mut self.entries, notes);
        put64(&mut self.entries, address);
        self.names.append(text.bytes());
        self.names.push(0);
    }
}

function putSegment(out: &mut Vector<u8>, name: str, memory: (usize, usize), file: (usize, usize), rights: u32, sections: u32): void {
    put32(out, 0x19);
    put32(out, 72 + sections * 80);
    putName(out, name);
    for (const value of [memory.0, memory.1, file.0, file.1] as [usize; 4]) { put64(out, *value as u64); }
    for (const value of [rights, rights, sections, 0] as [u32; 4]) { put32(out, *value); }
}

// Signatures store the highest byte first.
function putBig(out: &mut Vector<u8>, value: u32): void {
    for (const n of 0..4) { out.push((value >> (24 - n * 8) as u32 & 255) as u8); }
}

// Fill in a distance that counts from the end of its four bytes.
function near(out: &mut Vector<u8>, at: usize, to: i64): Result<void, String> {
    const distance = to - at as i64 - 4;
    if (distance >= 0x7FFFFFFF || distance < -0x7FFFFFFF) { return Err(String.from("more than two gigabytes")); }
    set32(out, at, truncate<u32, i64>(distance));
    return Ok();
}

// Complete a jump to a function.
function jump(out: &mut Vector<u8>, at: usize, to: usize): Result<void, String> {
    const distance = to as i64 - at as i64;
    if (distance >= 134217728 || distance < -134217728) { return Err(String.from("more than 128 megabytes of code")); }
    const code = get32(out, at);
    set32(out, at, code & 0xFC000000 | truncate<u32, i64>(distance >> 2) & 0x03FFFFFF);
    return Ok();
}

// Complete one of the two instructions that compute an address.
function completeAddress(out: &mut Vector<u8>, at: usize, to: usize, isPage: bool): void {
    const code = get32(out, at);
    if (isPage) {
        set32(out, at, code & 0x9F00001F | pageBits(at, to));
        return;
    }
    // Loads count in units of their size.
    let scale: u32 = 0;
    if ((code & 0x3B000000) == 0x39000000) { scale = (code & 0x04800000) == 0x04800000 && code >> 30 == 0 ? 4 : code >> 30; }
    set32(out, at, code & 0xFFC003FF | (to & 4095) as u32 >> scale << 10);
}

// The distance in pages for the instruction that computes one.
export function pageBits(at: usize, to: usize): u32 {
    const pages = truncate<u32, i64>((to >> 12) as i64 - (at >> 12) as i64);
    return (pages & 3) << 29 | (pages >> 2 & 0x7FFFF) << 5;
}

// Build a program from its own code and object files of C. The error says what
// only the linker of the system can do.
export function link(program: &ObjectFile, objects: &Vector<Vector<u8>>, name: str, kind: Processor): Result<Vector<u8>, String> {
    const system = Library.open(SYSTEM).mapErr((_) => String.from("a missing library of the system"))?;
    let linker = Linker {
        isX64: kind == Processor.X86_64, debug: &program.debug, compacts: Vector.new(),
        pieces: Vector.new(), names: Vector.new(), uses: Vector.new(), imports: Vector.new(), shared: Map.new(),
        starts: [0; 11], ends: [0; 11], fixups: Vector.new(), out: Vector.new(),
    };
    linker.addProgram(program)?;
    for (const object of objects) { linker.addObject(object)?; }
    linker.resolve(&system)?;
    linker.arrange();
    linker.copyPieces();
    linker.connect()?;
    return linker.finish(name);
}
