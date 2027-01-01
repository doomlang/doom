// Describes programs to debuggers in the format DWARF 4: which line an
// instruction belongs to, where variables are, and what their types contain.
//
// The parts about functions are written by the threads that translate them.
// Positions and types are only known at the end, so these parts remember where
// they mention them.
import { Compiler, InstanceKind } from "./compiler.dm";
import { put16, put32, put64 } from "./macho.dm";
import { Layouts } from "./native.dm";
import { TypeKind, USIZE } from "./types.dm";
import { currentDirectory } from "std/fs";
import { replace } from "std/memory";

// What a position counts from: a section of the program or of these tables.
export enum Origin { Text, Data, Zero, Abbreviations, Lines, Ranges, Frames }

// A position in a table. Those in the program take eight bytes, and the
// others four. The table already contains the distance from the origin.
export struct Mention {
    at: u32;
    origin: Origin;
}

export struct Table {
    bytes: Vector<u8>;
    mentions: Vector<Mention>;

    function new(): Table {
        return Table { bytes: Vector.new(), mentions: Vector.new() };
    }

    private function mention(self: &mut Table, origin: Origin, distance: usize): void {
        self.mentions.push(Mention { at: self.bytes.length as u32, origin: origin });
        if (origin <= Origin.Zero) { put64(&mut self.bytes, distance as u64); } else { put32(&mut self.bytes, distance as u32); }
    }
}

// The tables in the order of `TABLES`.
export struct DebugTables {
    info: Table;
    abbreviations: Table;
    lines: Table;
    ranges: Table;
    frames: Table;

    function new(): DebugTables {
        return DebugTables { info: Table.new(), abbreviations: Table.new(), lines: Table.new(), ranges: Table.new(), frames: Table.new() };
    }

    function all(self: &DebugTables): [&Table; 5] {
        return [&self.info, &self.abbreviations, &self.lines, &self.ranges, &self.frames];
    }

    // The bytes of a table for a program whose sections start at addresses.
    function placed(self: &DebugTables, index: usize, text: u64, data: u64, zeros: u64): Vector<u8> {
        const table = self.all()[index];
        let out = table.bytes.clone();
        for (const item of &table.mentions) {
            const start = match (item.origin) { Text => text, Data => data, Zero => zeros, _ => { continue; } };
            increase(&mut out, item.at as usize, start, 8);
        }
        return out;
    }

    function isEmpty(self: &DebugTables): bool { return self.info.bytes.isEmpty(); }
}

// Names without the prefix that each system has for them.
export const TABLES: [str; 5] = ["info", "abbrev", "line", "ranges", "frame"];

// Numbers of 7 bits for each byte.
function putNumber(out: &mut Vector<u8>, value: u64): void {
    let rest = value;
    while (rest > 127) {
        out.push((rest & 127) as u8 | 128);
        rest >>= 7;
    }
    out.push(rest as u8);
}

function putSigned(out: &mut Vector<u8>, value: i64): void {
    let rest = value;
    while (rest < -64 || rest > 63) {
        out.push((rest & 127) as u8 | 128);
        rest >>= 7;
    }
    out.push((rest & 127) as u8);
}

function putText(out: &mut Vector<u8>, text: str): void {
    out.append(text.bytes());
    out.push(0);
}

// What an entry is and which values follow. The numbers come from the format.
enum Entry {
    End, Program, Function, Procedure, Parameter, Variable, Block, ScatteredBlock, Base, Pointer, AnyPointer, Structure, Union, Member, Array,
    Extent, Enumeration, Enumerator, Alias,
}

const NAME: (u32, u32) = (0x03, 0x08);
const SIZE: (u32, u32) = (0x0B, 0x0F);
const TYPE: (u32, u32) = (0x49, 0x13);
const START: (u32, u32) = (0x11, 0x01);
const LENGTH: (u32, u32) = (0x12, 0x06);
const FILE: (u32, u32) = (0x3A, 0x0F);
const LINE: (u32, u32) = (0x3B, 0x0F);
const LOCATION: (u32, u32) = (0x02, 0x18);

function describeEntries(): Vector<u8> {
    let out = Vector<u8>.new();
    const define = (entry: Entry, tag: u32, hasChildren: bool, attributes: [](u32, u32), out: &mut Vector<u8>): void => {
        putNumber(out, entry as u64);
        putNumber(out, tag as u64);
        out.push(hasChildren ? 1 : 0);
        for (const (attribute, form) of attributes) {
            putNumber(out, *attribute as u64);
            putNumber(out, *form as u64);
        }
        out.push(0);
        out.push(0);
    };
    // The producer, the language, the directory, and the lines.
    define(Entry.Program, 0x11, true, [(0x25, 0x08), (0x13, 0x05), NAME, (0x1B, 0x08), START, (0x12, 0x07), (0x10, 0x17)], &mut out);
    define(Entry.Function, 0x2E, true, [NAME, FILE, LINE, START, LENGTH, TYPE], &mut out);
    define(Entry.Procedure, 0x2E, true, [NAME, FILE, LINE, START, LENGTH], &mut out);
    define(Entry.Parameter, 0x05, false, [NAME, FILE, LINE, TYPE, LOCATION], &mut out);
    define(Entry.Variable, 0x34, false, [NAME, FILE, LINE, TYPE, LOCATION], &mut out);
    define(Entry.Block, 0x0B, true, [START, LENGTH], &mut out);
    define(Entry.ScatteredBlock, 0x0B, true, [(0x55, 0x17)], &mut out);
    define(Entry.Base, 0x24, false, [NAME, (0x3E, 0x0B), SIZE], &mut out);
    define(Entry.Pointer, 0x0F, false, [TYPE], &mut out);
    define(Entry.AnyPointer, 0x0F, false, [], &mut out);
    define(Entry.Structure, 0x13, true, [NAME, SIZE], &mut out);
    define(Entry.Union, 0x17, true, [NAME, SIZE], &mut out);
    define(Entry.Member, 0x0D, false, [NAME, TYPE, (0x38, 0x0F)], &mut out);
    define(Entry.Array, 0x01, true, [TYPE], &mut out);
    define(Entry.Extent, 0x21, false, [(0x37, 0x0F)], &mut out);
    define(Entry.Enumeration, 0x04, true, [NAME, SIZE], &mut out);
    define(Entry.Alias, 0x16, false, [NAME, TYPE], &mut out);
    define(Entry.Enumerator, 0x28, false, [NAME, (0x1C, 0x0D)], &mut out);
    out.push(0);
    return out;
}

// Where a variable is while its function runs. Registers have the numbers of
// the format.
export enum Location {
    Register(number: u32),
    Memory(place: Distance),
    // The address of the variable is there.
    Behind(place: Distance),
    // The address of a list is there, which has the addresses of captures.
    Captured(place: Distance, index: usize),
}

// A distance from the address in a register.
export struct Distance {
    register: u32;
    offset: usize;
}

function putDistance(out: &mut Vector<u8>, place: Distance): void {
    out.push(0x70 + place.register as u8);
    putSigned(out, place.offset as i64);
}

function locationBytes(location: Location): Vector<u8> {
    let out = Vector<u8>.new();
    match (location) {
        Register(number) => {
            if (number < 32) {
                out.push(0x50 + number as u8);
            } else {
                out.push(0x90);
                putNumber(&mut out, number as u64);
            }
        },
        Memory(place) => { putDistance(&mut out, place); },
        Behind(place) => {
            putDistance(&mut out, place);
            out.push(6);
        },
        Captured(place, index) => {
            putDistance(&mut out, place);
            out.append(&[6 as u8, 0x23]);
            putNumber(&mut out, index as u64 * 8);
            out.push(6);
        },
    }
    return out;
}

// A variable with the instructions that can see it, counted from the start of
// its function. Variables that share their name with no other one do not need
// a range.
export struct Variable {
    name: u32;
    type: u32;
    source: u32;
    isParameter: bool;
    location: Location;
    ranges: Vector<(u32, u32)>;
}

// A position in the code and the one in the source it comes from.
export struct Step {
    at: u32;
    source: u32;
}

// A function that is ready to be described.
export struct Described {
    name: str;
    source: u32;
    // Zero stands for nothing.
    result: u32;
    start: u32;
    end: u32;
    steps: Vector<Step>;
    variables: Vector<Variable>;
}

// How a function treats the stack, for finding out who called it. Registers
// have the numbers of the format.
export struct Unwinding {
    start: u32;
    end: u32;
    // Where the saved registers are in place, and where the function gave
    // everything back.
    ready: u32;
    left: u32;
    // Saved registers and how many words they are below the frame.
    saved: Vector<(u32, u32)>;
    // Bytes from the frame to the stack of the caller.
    size: u32;
}

// The start of an entry for a function at a known address.
function startEntry(out: &mut Vector<u8>, start: u64, size: u32): usize {
    const at = out.length;
    put32(out, 0);
    put32(out, 0);
    put64(out, start);
    put64(out, size as u64);
    return at;
}

function endEntry(out: &mut Vector<u8>, start: usize): void {
    while ((out.length - start) % 8 != 0) { out.push(0); }
    const length = (out.length - start - 4) as u64;
    increase(out, start, length, 4);
}

// A C function that keeps the address to return to in its register.
export function unwindPlain(out: &mut Vector<u8>, start: u64, size: u32, distance: u32, isX64: bool): void {
    const at = startEntry(out, start, size);
    if (distance > (isX64 ? 8 : 0)) {
        // The first instruction moves the stack.
        out.append(&[0x44 as u8, 14]);
        putNumber(out, distance as u64);
    }
    endEntry(out, at);
}

// A C function with a frame. Saved registers are a number of words below the
// stack of its caller.
export function unwindFramed(out: &mut Vector<u8>, start: u64, size: u32, saved: &Vector<(u32, u32)>, isX64: bool): void {
    const at = startEntry(out, start, size);
    const frame: u32 = isX64 ? 6 : 29;
    out.append(&[0x44 as u8, 12, frame as u8, 16]);
    putSaved(out, frame, 2);
    if (!isX64) { putSaved(out, 30, 1); }
    for (const (register, words) of saved) { putSaved(out, *register, *words); }
    endEntry(out, at);
}

function putSaved(out: &mut Vector<u8>, register: u32, words: u32): void {
    out.push(5);
    putNumber(out, register as u64);
    putNumber(out, words as u64);
}

const SPECIAL_LINES: u32 = 13;

// What one thread found out about its functions.
export struct Written {
    info: Vector<u8>;
    // Places in `info` that need something later: the address of code that
    // is at a distance from the start of this part, a place in `ranges`, or a
    // type.
    starts: Vector<u32>;
    rangeUses: Vector<u32>;
    typeUses: Vector<(u32, u32)>;
    ranges: Vector<u8>;
    frames: Vector<u8>;
    frameStarts: Vector<u32>;
    lines: Vector<u8>;
}

export struct Notes {
    private compiler: &Compiler;
    private layouts: &Layouts;
    private isX64: bool;
    out: Written;
    // The state of the list of lines.
    private at: u32;
    private file: u32;
    private line: u32;

    function new(compiler: &Compiler, layouts: &Layouts, isX64: bool): Notes {
        return Notes {
            compiler: compiler, layouts: layouts, isX64: isX64, at: 0, file: 1, line: 1,
            out: Written {
                info: Vector.new(), starts: Vector.new(), rangeUses: Vector.new(), typeUses: Vector.new(), ranges: Vector.new(),
                frames: Vector.new(), frameStarts: Vector.new(), lines: Vector.new(),
            },
        };
    }

    private function entry(self: &mut Notes, entry: Entry): void { putNumber(&mut self.out.info, entry as u64); }

    private function name(self: &mut Notes, text: str): void { putText(&mut self.out.info, text); }

    private function type(self: &mut Notes, id: u32): void {
        self.out.typeUses.push((self.out.info.length as u32, id));
        put32(&mut self.out.info, 0);
    }

    private function code(self: &mut Notes, at: u32): void {
        self.out.starts.push(self.out.info.length as u32);
        put64(&mut self.out.info, at as u64);
    }

    // File and line of a position. Files count from one.
    private function place(self: &mut Notes, source: u32): void {
        const at = self.compiler.sources.locate(source);
        putNumber(&mut self.out.info, at.file as u64 + 1);
        putNumber(&mut self.out.info, at.line as u64);
    }

    private function variable(self: &mut Notes, item: &Variable): void {
        self.entry(item.isParameter ? Entry.Parameter : Entry.Variable);
        self.name(self.compiler.text(item.name));
        self.place(item.source);
        self.type(item.type);
        const location = locationBytes(item.location);
        putNumber(&mut self.out.info, location.length as u64);
        self.out.info.append(&location);
    }

    // Types

    private function base(self: &mut Notes, name: str, encoding: u8, size: usize): void {
        self.entry(Entry.Base);
        self.name(name);
        self.out.info.push(encoding);
        putNumber(&mut self.out.info, size as u64);
    }

    private function structure(self: &mut Notes, entry: Entry, name: str, size: usize): void {
        self.entry(entry);
        self.name(name);
        putNumber(&mut self.out.info, size as u64);
    }

    private function pair(self: &mut Notes, name: str, first: (str, u32), second: (str, u32)): void {
        self.structure(Entry.Structure, name, 16);
        for (const (n, (part, type)) of [first, second].iterate().enumerate()) {
            self.entry(Entry.Member);
            self.name(*part);
            self.type(*type);
            putNumber(&mut self.out.info, n as u64 * 8);
        }
        self.entry(Entry.End);
    }

    // The fields of a struct or tuple, or the payload of a variant.
    private function members(self: &mut Notes, type: u32, variant: u32): void {
        const compiler = self.compiler;
        const ty = compiler.types.get(type);
        const fields = ty.kind == TypeKind.Tuple ? 0 : ty.kind == TypeKind.Enum ? compiler.variantNode(type, variant).b : compiler.ast.get(ty.data).c;
        for (const (n, part) of compiler.shapes.partsOf(type, variant).iterate().enumerate()) {
            if (self.layouts.size(*part) == 0) { continue; }
            self.entry(Entry.Member);
            const name = fields == 0 ? "" : compiler.text(compiler.ast.get(compiler.ast.item(fields, n as u32)).a);
            if (name.isEmpty()) { self.name(&`${n}`); } else { self.name(name); }
            self.type(*part);
            putNumber(&mut self.out.info, self.layouts.part(compiler, type, variant, n as u32) as u64);
        }
    }

    // A member at the start whose type is at a known place.
    private function member(self: &mut Notes, name: str, type: usize): void {
        self.entry(Entry.Member);
        self.name(name);
        put32(&mut self.out.info, type as u32);
        putNumber(&mut self.out.info, 0);
    }

    // Functions

    function describe(self: &mut Notes, item: &Described): void {
        self.entry(item.result == 0 ? Entry.Procedure : Entry.Function);
        self.name(item.name);
        self.place(item.source);
        self.code(item.start);
        put32(&mut self.out.info, item.end - item.start);
        if (item.result != 0) { self.type(item.result); }
        // Variables whose name exists twice are in blocks of their own. An
        // outer one starts earlier and ends later.
        let open = Vector<u32>.new();
        for (const variable of &item.variables) { if (variable.ranges.isEmpty()) { self.variable(variable); } }
        for (const variable of &item.variables) {
            if (variable.ranges.isEmpty()) { continue; }
            const ranges = &variable.ranges;
            while (open.length > 0 && open[open.length - 1] <= ranges[0].0) {
                const _ = open.pop();
                self.entry(Entry.End);
            }
            open.push(ranges[0].1);
            if (ranges.length == 1) {
                self.entry(Entry.Block);
                self.code(item.start + ranges[0].0);
                put32(&mut self.out.info, ranges[0].1 - ranges[0].0);
            } else {
                self.entry(Entry.ScatteredBlock);
                self.out.rangeUses.push(self.out.info.length as u32);
                const place = self.out.ranges.length as u32;
                put32(&mut self.out.info, place);
                for (const (from, to) of ranges) {
                    put64(&mut self.out.ranges, (item.start + *from) as u64);
                    put64(&mut self.out.ranges, (item.start + *to) as u64);
                }
                put64(&mut self.out.ranges, 0);
                put64(&mut self.out.ranges, 0);
            }
            self.variable(variable);
        }
        for (const _ of 0..open.length + 1) { self.entry(Entry.End); }

        for (const n of 0..item.steps.length) {
            const step = item.steps[n];
            // The second step follows the code that prepares the function.
            self.step(item.start + step.at, step.source, n == 1);
        }
    }

    private function step(self: &mut Notes, at: u32, source: u32, isReady: bool): void {
        const hint = (self.file as usize - 1, self.line);
        const (file, line) = self.compiler.sources.lineAt(source, hint);
        if (self.out.lines.isEmpty()) {
            self.out.lines.append(&[0 as u8, 9, 2]);
            put64(&mut self.out.lines, 0);
        } else if (!isReady && file as u32 + 1 == self.file && line == self.line) {
            return;
        }
        if (file as u32 + 1 != self.file) {
            self.file = file as u32 + 1;
            self.out.lines.push(4);
            putNumber(&mut self.out.lines, self.file as u64);
        }
        if (isReady) { self.out.lines.push(10); }
        const (distance, change) = (at - self.at, line as i64 - self.line as i64);
        const code = change + 3 + distance as i64 * 12 + SPECIAL_LINES as i64;
        if (change >= -3 && change < 9 && code < 256) {
            self.out.lines.push(code as u8);
        } else {
            self.out.lines.push(2);
            putNumber(&mut self.out.lines, distance as u64);
            self.out.lines.push(3);
            putSigned(&mut self.out.lines, change);
            self.out.lines.push(1);
        }
        (self.at, self.line) = (at, line);
    }

    function unwinding(self: &mut Notes, item: &Unwinding): void {
        const out = &mut self.out.frames;
        const start = startEntry(out, item.start as u64, item.end - item.start);
        self.out.frameStarts.push(start as u32 + 8);
        // The caller is above the frame and the address to return to.
        const (pushed, framed) = self.isX64 ? (1 as u32, 4 as u32) : (4, 8);
        const (stack, frame) = self.isX64 ? (7 as u32, 6 as u32) : (31, 29);
        let at: u32 = 0;
        const advance = (to: u32, out: &mut Vector<u8>): void => {
            if (to == at) { return; }
            out.push(4);
            put32(out, to - at);
            at = to;
        };
        advance(pushed, out);
        out.push(14);
        putNumber(out, item.size as u64);
        putSaved(out, frame, item.size / 8);
        if (!self.isX64) { putSaved(out, 30, item.size / 8 - 1); }
        advance(framed, out);
        out.push(13);
        putNumber(out, frame as u64);
        advance(item.ready - item.start, out);
        for (const (register, words) of &item.saved) { putSaved(out, *register, *words); }
        if (item.left > item.start) {
            // Remember the state for the code that follows the return.
            advance(item.left - item.start, out);
            out.append(&[10 as u8, 12]);
            putNumber(out, stack as u64);
            putNumber(out, self.isX64 ? 8 : 0);
            for (const register of self.isX64 ? [frame, frame] : [frame, 30 as u32]) {
                out.push(6);
                putNumber(out, *register as u64);
            }
            advance(item.left - item.start + (self.isX64 ? 1 : 4), out);
            out.push(11);
        }
        endEntry(out, start);
    }

    // What was written, with the end of the code.
    function finish(self: Notes, end: usize): Written {
        let out = self.out;
        if (out.lines.isEmpty()) { return out; }
        out.lines.push(2);
        putNumber(&mut out.lines, end as u64 - self.at as u64);
        out.lines.append(&[0 as u8, 1, 1]);
        return out;
    }
}

// Add to a number in a table.
function increase(out: &mut Vector<u8>, at: usize, value: u64, size: usize): void {
    let rest = value;
    for (const n of 0..size) { rest += out[at + n] as u64 << (n * 8) as u64; }
    for (const n of 0..size) { out[at + n] = (rest >> (n * 8) as u64 & 255) as u8; }
}

// Puts the parts together.
export struct Describer {
    private compiler: &Compiler;
    private layouts: &Layouts;
    private isX64: bool;
    tables: DebugTables;
    // Types, and the places that mention them.
    private notes: Notes;
    private typeUses: Vector<(u32, u32)>;
    private sizeAt: usize;
    // Where the types start.
    private typesAt: usize;

    function new(compiler: &Compiler, layouts: &Layouts, isX64: bool): Describer {
        let describer = Describer {
            compiler: compiler, layouts: layouts, isX64: isX64, tables: DebugTables.new(), notes: Notes.new(compiler, layouts, isX64),
            typeUses: Vector.new(), sizeAt: 0, typesAt: 0,
        };
        describer.tables.abbreviations.bytes = describeEntries();
        const info = &mut describer.tables.info;
        put32(&mut info.bytes, 0);
        put16(&mut info.bytes, 4);
        info.mention(Origin.Abbreviations, 0);
        info.bytes.push(8);
        putNumber(&mut info.bytes, Entry.Program as u64);
        putText(&mut info.bytes, "doom");
        // Debuggers do not know DOOM. They read expressions as C.
        put16(&mut info.bytes, 12);
        putText(&mut info.bytes, compiler.sources.files.length == 0 ? "" : compiler.sources.files[0].path.asStr());
        putText(&mut info.bytes, &(currentDirectory().ok() ?? String.new()));
        info.mention(Origin.Text, 0);
        describer.sizeAt = info.bytes.length;
        put64(&mut info.bytes, 0);
        info.mention(Origin.Lines, 0);
        describer.startLines();
        describer.startFrames();
        return describer;
    }

    private function startLines(self: &mut Describer): void {
        const out = &mut self.tables.lines.bytes;
        put32(out, 0);
        put16(out, 4);
        put32(out, 0);
        const start = out.length;
        // Instructions are single bytes, every position starts a statement,
        // and lines change by -3 to 8 in short entries.
        for (const value of [1, 1, 1, 0xFD, 12, SPECIAL_LINES as u8] as [u8; 6]) { out.push(*value); }
        out.append(&[0 as u8, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1]);
        out.push(0);
        for (const file of &self.compiler.sources.files) {
            putText(out, &file.path);
            for (const _ of 0..3) { out.push(0); }
        }
        out.push(0);
        const length = (out.length - start) as u64;
        increase(out, start - 4, length, 4);
    }

    private function startFrames(self: &mut Describer): void {
        const out = &mut self.tables.frames.bytes;
        put32(out, 20);
        put32(out, 0xFFFFFFFF);
        // Code counts in bytes and the stack in words below the caller.
        out.append(&[4 as u8, 0, 8, 0, 1, 0x78]);
        if (self.isX64) {
            // The address to return to is at the top.
            out.append(&[16 as u8, 12, 7, 8, 0x80 | 16, 1]);
        } else {
            out.append(&[30 as u8, 12, 31, 0]);
        }
        out.resize(24, 0);
    }

    // Add what a thread wrote about the code that starts at a position.
    function add(self: &mut Describer, notes: &Written, start: usize): void {
        const info = &mut self.tables.info;
        const (base, rangeBase) = (info.bytes.length, self.tables.ranges.bytes.length);
        info.bytes.append(&notes.info);
        for (const at of &notes.starts) {
            increase(&mut info.bytes, base + *at as usize, start as u64, 8);
            info.mentions.push(Mention { at: base as u32 + *at, origin: Origin.Text });
        }
        for (const at of &notes.rangeUses) {
            increase(&mut info.bytes, base + *at as usize, rangeBase as u64, 4);
            info.mentions.push(Mention { at: base as u32 + *at, origin: Origin.Ranges });
        }
        for (const (at, type) of &notes.typeUses) { self.typeUses.push((base as u32 + *at, *type)); }

        // Ranges count from the start of the program.
        const ranges = &mut self.tables.ranges.bytes;
        for (const at of (0..notes.ranges.length / 16)) {
            const range = notes.ranges[at * 16..at * 16 + 16];
            const isEnd = range.every((byte) => *byte == 0);
            const place = ranges.length;
            ranges.append(range);
            if (isEnd) { continue; }
            increase(ranges, place, start as u64, 8);
            increase(ranges, place + 8, start as u64, 8);
        }

        const frames = &mut self.tables.frames;
        const frameBase = frames.bytes.length;
        frames.bytes.append(&notes.frames);
        for (const at of &notes.frameStarts) {
            const place = frameBase + *at as usize;
            increase(&mut frames.bytes, place, start as u64, 8);
            frames.mentions.push(Mention { at: place as u32 - 4, origin: Origin.Frames });
            frames.mentions.push(Mention { at: place as u32, origin: Origin.Text });
        }

        if (notes.lines.isEmpty()) { return; }
        const lines = &mut self.tables.lines;
        const at = lines.bytes.length + 3;
        lines.bytes.append(&notes.lines);
        increase(&mut lines.bytes, at, start as u64, 8);
        lines.mentions.push(Mention { at: at as u32, origin: Origin.Text });
    }

    // Describe a global at a distance from the start of its section.
    function global(self: &mut Describer, id: u32, origin: Origin, offset: usize): void {
        const instance = &self.compiler.instances[id];
        if (instance.kind != InstanceKind.Global || self.layouts.size(instance.result) == 0 || instance.name == "constant") { return; }
        const base = self.tables.info.bytes.length;
        let notes = Notes.new(self.compiler, self.layouts, self.isX64);
        notes.entry(Entry.Variable);
        notes.name(&instance.name);
        notes.place(self.compiler.ast.get(instance.node).start);
        notes.type(instance.result);
        notes.out.info.append(&[9 as u8, 3]);
        for (const (at, type) of &notes.out.typeUses) { self.typeUses.push((base as u32 + *at, *type)); }
        self.tables.info.bytes.append(&notes.out.info);
        self.tables.info.mention(origin, offset);
    }

    // Describe all types that something mentions, and what they contain.
    private function types(self: &mut Describer): void {
        const count = self.compiler.types.list.length;
        let known = Vector<u32>.new();
        known.resize(count * 2 + EXTRA as usize, 0);
        self.typesAt = self.tables.info.bytes.length;
        let wanted = Vector<u32>.new();
        for (const (_, type) of &self.typeUses) {
            if (known[*type] != 0) { continue; }
            known[*type] = 1;
            wanted.push(*type);
        }
        let (seen, next) = (0 as usize, 0 as usize);
        while (next < wanted.length) {
            const type = wanted[next];
            next += 1;
            known[type] = (self.typesAt + self.notes.out.info.length) as u32;
            if (type as usize < count) { self.writeType(type); } else { self.extraType(type - count as u32); }
            while (seen < self.notes.out.typeUses.length) {
                const (_, other) = self.notes.out.typeUses[seen];
                seen += 1;
                if (known[other] != 0) { continue; }
                known[other] = 1;
                wanted.push(other);
            }
        }
        const info = &mut self.tables.info.bytes;
        info.append(&self.notes.out.info);
        for (const (at, type) of &self.typeUses) { increase(info, *at as usize, known[*type] as u64, 4); }
        for (const (at, type) of &self.notes.out.typeUses) { increase(info, self.typesAt + *at as usize, known[*type] as u64, 4); }
    }

    // Types that DOOM has no name for get numbers behind the others.
    private function extra(self: &Describer, number: u32): u32 { return self.compiler.types.list.length as u32 + number; }

    private function extraType(self: &mut Describer, number: u32): void {
        const notes = &mut self.notes;
        match (number) {
            ANY_POINTER => { notes.entry(Entry.AnyPointer); },
            // Debuggers show what is behind a pointer to this type as text.
            LETTER => { notes.base("char", 6, 1); },
            _ => {
                notes.entry(Entry.Pointer);
                notes.type(number == LETTERS ? self.compiler.types.list.length as u32 + LETTER : number - EXTRA);
            },
        }
    }

    private function writeType(self: &mut Describer, type: u32): void {
        const compiler = self.compiler;
        const ty = compiler.types.get(type);
        const size = self.layouts.size(type);
        const (anyPointer, letters, pointers) = (self.extra(ANY_POINTER), self.extra(LETTERS), self.extra(EXTRA));
        const notes = &mut self.notes;
        match (ty.kind) {
            Reference | Pointer => {
                const inner = compiler.types.argument(type, 0);
                if (size == 16) {
                    notes.pair(&compiler.describe(type), ("value", anyPointer), ("methods", anyPointer));
                } else if (compiler.types.kind(inner) == TypeKind.Void) {
                    notes.entry(Entry.AnyPointer);
                } else {
                    notes.entry(Entry.Pointer);
                    notes.type(inner);
                }
            },
            ForeignFunction => { notes.entry(Entry.AnyPointer); },
            Function => { notes.pair(&compiler.describe(type), ("code", anyPointer), ("captures", anyPointer)); },
            Str => { notes.pair("str", ("ptr", letters), ("length", USIZE)); },
            Slice => { notes.pair(&compiler.describe(type), ("ptr", pointers + compiler.types.argument(type, 0)), ("length", USIZE)); },
            Array | Simd => {
                notes.entry(Entry.Array);
                notes.type(compiler.types.argument(type, 0));
                notes.entry(Entry.Extent);
                putNumber(&mut notes.out.info, ty.data as u64);
                notes.entry(Entry.End);
            },
            Tuple | Struct => {
                notes.structure(Entry.Structure, &compiler.describe(type), size);
                notes.members(type, 0);
                notes.entry(Entry.End);
            },
            Enum => { self.enumeration(type); },
            Bool => { notes.base("bool", 2, 1); },
            _ => {
                // Debuggers show numbers under their name in C, unless they
                // have another one.
                const isSigned = compiler.types.isSigned(type);
                notes.entry(Entry.Alias);
                notes.name(&compiler.describe(type));
                const base = (self.typesAt + notes.out.info.length + 4) as u32;
                put32(&mut notes.out.info, base);
                if (compiler.types.isFloat(type)) {
                    notes.base(size == 4 ? "float" : "double", 4, size);
                    return;
                }
                const name = match (size) { 1 => "char", 2 => "short", 4 => "int", 8 => "long", 16 => "__int128", _ => "void" };
                notes.base(&`${isSigned ? size == 1 ? "signed " : "" : "unsigned "}${name}`, isSigned ? (size == 1 ? 6 : 5) : (size == 1 ? 8 : 7), size);
            },
        }
    }

    // An enum is a number. With payloads, it is a union of that number and a
    // structure for each variant that has one.
    private function enumeration(self: &mut Describer, type: u32): void {
        const compiler = self.compiler;
        const notes = &mut self.notes;
        const name = compiler.describe(type);
        const count = compiler.fieldCount(type);
        const isPlain = (0..count).every((variant) => compiler.shapes.partsOf(type, variant).length == 0);
        if (!isPlain) { notes.structure(Entry.Union, &name, self.layouts.size(type)); }
        const tagAt = self.typesAt + notes.out.info.length;
        notes.structure(Entry.Enumeration, isPlain ? name.asStr() : "tag", self.layouts.tagSize(type));
        for (const variant of 0..count) {
            notes.entry(Entry.Enumerator);
            notes.name(compiler.text(compiler.variantNode(type, variant).a));
            putSigned(&mut notes.out.info, compiler.shapes.tag(type, variant));
        }
        notes.entry(Entry.End);
        if (isPlain) { return; }
        notes.member("tag", tagAt);
        for (const variant of 0..count) {
            if (compiler.shapes.partsOf(type, variant).length == 0) { continue; }
            const text = compiler.text(compiler.variantNode(type, variant).a);
            const at = self.typesAt + notes.out.info.length;
            notes.structure(Entry.Structure, text, self.layouts.size(type));
            notes.members(type, variant);
            notes.entry(Entry.End);
            notes.member(text, at);
        }
        notes.entry(Entry.End);
    }

    // The finished tables of a program with a number of bytes of code.
    function finish(self: &mut Describer, size: usize): DebugTables {
        self.types();
        const info = &mut self.tables.info.bytes;
        putNumber(info, Entry.End as u64);
        increase(info, self.sizeAt, size as u64, 8);
        const length = info.length as u64 - 4;
        increase(info, 0, length, 4);
        const lines = &mut self.tables.lines.bytes;
        const rest = lines.length as u64 - 4;
        increase(lines, 0, rest, 4);
        return replace(&mut self.tables, DebugTables.new());
    }
}

// Numbers behind those of all types. Pointers to each type follow.
const ANY_POINTER: u32 = 0;
const LETTER: u32 = 1;
const LETTERS: u32 = 2;
const EXTRA: u32 = 3;
