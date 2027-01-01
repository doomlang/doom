// Puts the machine code of a program together: functions, data, and the
// places that refer to others.
import { globalOrder } from "./cgen.dm";
import { Compiler, InstanceKind, NO_METHOD } from "./compiler.dm";
import { DebugTables, Describer, Written, Origin } from "./dwarf.dm";
import { emit, getReady } from "./emit.dm";
import { referencesOf } from "./inline.dm";
import { fillTo } from "./macho.dm";
import { Platform } from "./machine.dm";
import { Body, Instruction, Local, Op, OperandKind, Place } from "./mir.dm";
import { GLOBALS, HELPERS, Layouts, Link, LinkKind, MAIN, PROBE, Routine, RUN, Signature, Writer } from "./native.dm";
import { complete, optimize } from "./optimize.dm";
import { Lent } from "./share.dm";
import { EMPTY } from "./symbols.dm";
import { I32, NEVER, TypeKind, VOID } from "./types.dm";
import { Symbol, symbolKey } from "./units.dm";
import { findMistake } from "./verify.dm";
import { truncate } from "std/core/intrinsics";
import { Processor, System } from "std/os";
import { environment } from "std/process";
import { parallelMap } from "std/thread";

// Instructions of the functions that one task translates.
const RANGE_SIZE: usize = 5000;

export enum Section { Text, Data, Zero, Elsewhere }

export struct ObjectSymbol {
    name: String;
    section: Section;
    offset: usize;
    isExported: bool;
}

// Something that only the linker can fill in.
export struct ObjectLink {
    // Distance from the start of the section in bytes.
    at: u32;
    kind: LinkKind;
    symbol: u32;
    addend: u64;
}

export struct ObjectFile {
    text: Vector<u8>;
    data: Vector<u8>;
    zeroSize: usize;
    symbols: Vector<ObjectSymbol>;
    textLinks: Vector<ObjectLink>;
    dataLinks: Vector<ObjectLink>;
    // What debuggers want to know. Nothing when nobody debugs the program.
    debug: DebugTables;
}

// The code of several functions, and the texts behind it.
struct Chunk {
    notes: Written;
    code: Vector<u8>;
    texts: Vector<u8>;
    links: Vector<Link>;
    routines: Vector<Routine>;
    wanted: Vector<u64>;
    problem: String;
}

function finished(writer: Writer): Chunk {
    let own = writer;
    own.finish();
    const size = own.asm.position();
    return Chunk {
        notes: own.notes.finish(size), code: own.asm.bytes(), texts: own.texts, links: own.links, routines: own.routines, wanted: own.wanted,
        problem: own.problem,
    };
}

// Write a function without the optimizer.
function compileSimply(writer: &mut Writer, compiler: &Compiler, id: u32, key: u64): void {
    const instance = &compiler.instances[id];
    const body = match (&instance.body) { Some(found) => found, None => { return; } };
    if (compiler.isComputed(id)) { return; }
    writer.compile(key, body, Signature { isClosure: instance.kind == InstanceKind.Closure, isTracked: compiler.isTracked(id) });
    if (body.resumable) { writer.dropFrame(body, id); }
    writer.finishBlocks();
}

struct Target {
    section: Section;
    offset: usize;
}

struct Program {
    compiler: &Compiler;
    layouts: &Layouts;
    platform: Platform;
    // What C puts before the names of functions.
    prefix: str;
    isLibrary: bool;
    file: ObjectFile;
    places: Map<u64, Target>;
    // Symbols of other files by their keys.
    foreign: Map<u64, u32>;
    // Places in the data that hold an address: where, of what, and a
    // distance from there.
    pointers: Vector<(usize, u64, u64)>;
    blocks: Map<u64, u32>;
    problem: String;

    private function translateAll(self: &mut Program, main: u32 | null, tests: bool, isDescribed: bool): Vector<Chunk> {
        const (compiler, platform) = (self.compiler, self.platform);
        let ranges = Vector<(usize, usize)>.new();
        let (first, work) = (0 as usize, 0 as usize);
        for (const id of 0..compiler.instances.length) {
            work += match (&compiler.instances[id].body) { Some(body) => body.code.length, None => 0 };
            if (work < RANGE_SIZE) { continue; }
            ranges.push((first, id + 1));
            first = id + 1;
            work = 0;
        }
        ranges.push((first, compiler.instances.length));
        const (lent, layouts) = (Lent.new(compiler), Lent.new(self.layouts));
        let chunks = parallelMap(&ranges, (range) => {
            const compiler = lent.get();
            let writer = Writer.new(compiler, layouts.get(), platform, isDescribed);
            for (const id of range.0..range.1) {
                const instance = &compiler.instances[id];
                const body = match (&instance.body) { Some(found) => found, None => { continue; } };
                if (compiler.isComputed(id as u32)) { continue; }
                const signature = Signature { isClosure: instance.kind == InstanceKind.Closure, isTracked: compiler.isTracked(id as u32) };
                writer.compile(symbolKey(Symbol.Function, id as u32), body, signature);
                if (body.resumable) { writer.dropFrame(body, id as u32); }
                writer.finishBlocks();
            }
            return finished(writer);
        });

        // What the functions asked for can ask for more.
        let writer = Writer.new(compiler, self.layouts, platform, isDescribed);
        self.entry(&mut writer, main, tests);
        for (const chunk of &chunks) { for (const key of &chunk.wanted) { writer.want((*key >> 32) as u32, (*key & 0xFFFFFFFF) as u32); } }
        for (const table of &compiler.tables) {
            for (const method of &table.methods) {
                if (*method != NO_METHOD && compiler.isTracked(*method)) { writer.want(Symbol.Receiver as u32, *method); }
            }
        }
        let next: usize = 0;
        while (next < writer.wanted.length) {
            const key = writer.wanted[next];
            const (kind, id) = (key >> 32, (key & 0xFFFFFFFF) as u32);
            next += 1;
            if (kind == Symbol.Destructor as u64) {
                writer.destructor(id);
            } else if (kind == Symbol.Entry as u64) {
                if (id == PROBE) { writer.probe(); }
            } else {
                writer.forward(key, id, kind == Symbol.Wrapper as u64);
            }
        }
        chunks.push(finished(writer));
        return chunks;
    }

    private function entry(self: &Program, writer: &mut Writer, main: u32 | null, tests: bool): void {
        const compiler = self.compiler;
        let order = Vector<u32>.new();
        for (const id of globalOrder(compiler).intoIterator()) { if (!compiler.isComputed(id)) { order.push(id); } }
        writer.callAll(symbolKey(Symbol.Entry, GLOBALS), &order);
        if (!tests) {
            // The program that uses a library starts it.
            if (main == null) { return; }
            const body = self.runner(main!);
            writer.compile(symbolKey(Symbol.Entry, RUN), &body, Signature { isClosure: false, isTracked: false });
        }
        writer.main(tests, self.testCount());
    }

    private function testCount(self: &Program): usize {
        return self.compiler.instances.iterate().filter((item) => item.kind == InstanceKind.Test).count();
    }

    // The same with the optimizer. It leaves out functions that nobody calls
    // once their code is somewhere else.
    private function optimizeAll(self: &mut Program, main: u32 | null, tests: bool): Vector<Chunk> {
        const (compiler, platform) = (self.compiler, self.platform);
        let writer = Writer.new(compiler, self.layouts, platform, false);
        const done = optimize(compiler, self.layouts, platform, writer.asm.get().roles());
        let chunks = Vector<Chunk>.new();
        self.entry(&mut writer, main, tests);

        // Everything that the program needs, starting with what the system calls.
        let open = Vector<u64>.new();
        let isKnown = Map<u64, bool>.new();
        let needed = Vector<u32>.new();
        for (const table of &compiler.tables) {
            for (const method of &table.methods) {
                if (*method != NO_METHOD) { open.push(symbolKey(compiler.isTracked(*method) ? Symbol.Receiver : Symbol.Function, *method)); }
            }
        }
        for (const id of 0..compiler.instances.length as u32) {
            const instance = &compiler.instances[id];
            if (instance.exported || instance.kind == InstanceKind.Test || self.isLibrary && instance.kind == InstanceKind.Global) { open.push(symbolKey(Symbol.Function, id)); }
        }
        let seen: usize = 0;
        while (true) {
            while (seen < writer.links.length) {
                open.push(writer.links[seen].key);
                seen += 1;
            }
            const key = open.pop() ?? break;
            if (isKnown.set(key, true) != null) { continue; }
            const (kind, id) = (key >> 32, (key & 0xFFFFFFFF) as u32);
            const place = done.places.get(&key);
            if (place != null) {
                needed.push(*place!);
                open.append(&referencesOf(&done.graphs[*place!]));
            } else if (kind == Symbol.Destructor as u64) {
                writer.destructor(id);
            } else if (kind == Symbol.Wrapper as u64 || kind == Symbol.Receiver as u64) {
                writer.forward(key, id, kind == Symbol.Wrapper as u64);
            } else if (kind == Symbol.Function as u64) {
                compileSimply(&mut writer, compiler, id, key);
            }
        }

        let owners = Vector.filled(0 as u64, done.graphs.length);
        for (const (key, place) of &done.places) { owners[*place] = *key; }
        needed.sort();
        let ranges = Vector<(usize, usize)>.new();
        let (first, work) = (0 as usize, 0 as usize);
        for (const n of 0..needed.length) {
            work += done.graphs[needed[n]].values.length;
            if (work < RANGE_SIZE) { continue; }
            ranges.push((first, n + 1));
            first = n + 1;
            work = 0;
        }
        ranges.push((first, needed.length));
        const (lent, layouts, graphs) = (Lent.new(compiler), Lent.new(self.layouts), Lent.new(&done.graphs));
        const origins = Lent.new(&done.origins);
        // Tests want to know about it.
        const isStrict = environment("DOOM_STRICT") != null;
        const written = parallelMap(&ranges, (range) => {
            let writer = Writer.new(lent.get(), layouts.get(), platform, false);
            for (const n of range.0..range.1) {
                const key = owners[needed[n]];
                let graph = graphs.get()[needed[n]].clone();
                complete(&mut graph, lent.get(), writer.asm.get());
                // The simpler translation is right when a step made a mistake.
                const mistake = findMistake(&graph);
                if (mistake != null && isStrict) {
                    const what = key >> 32 == Symbol.Function as u64 ? lent.get().instances[(key & 0xFFFFFFFF) as u32].name.clone() : `function ${key}`;
                    panic(`the optimizer made a mistake in ${what}: ${mistake!}`);
                }
                const ready = mistake != null ? null : getReady(graph, writer.asm.get());
                if (ready != null) { writer = emit(ready!, key, writer, platform.system == System.Windows); continue; }
                const id = (key & 0xFFFFFFFF) as u32;
                if (key >> 32 == Symbol.Destructor as u64) {
                    writer.destructor(id);
                } else if (key >> 32 == Symbol.Block as u64 || key >> 32 == Symbol.Frame as u64) {
                    writer.refuse("a closure that needs too many registers");
                } else {
                    // A copy takes the same arguments as its function.
                    const origin = key >> 32 == Symbol.Copy as u64 ? origins.get()[id] : key;
                    compileSimply(&mut writer, lent.get(), (origin & 0xFFFFFFFF) as u32, key);
                }
            }
            return finished(writer);
        });
        for (const chunk of written.intoIterator()) { chunks.push(chunk); }
        if (chunks.iterate().some((chunk) => chunk.wanted.contains(&symbolKey(Symbol.Entry, PROBE))) || writer.wanted.contains(&symbolKey(Symbol.Entry, PROBE))) { writer.probe(); }
        chunks.push(finished(writer));
        return chunks;
    }

    // A function that calls `main` and returns the status of the program.
    private function runner(self: &Program, main: u32): Body {
        const compiler = self.compiler;
        let body = Body.new(I32);
        let steps = Vector<u32>.from([main]);
        if (compiler.starter != 0) { steps.push(compiler.starter); }
        if (compiler.finisher != 0) { steps.push(compiler.finisher); }
        body.locals.push(Local { name: EMPTY, type: I32, node: 0, mutable: false, temporary: false, needsDrop: false });
        body.places.push(Place { local: 0, first: 0, count: 0, type: I32, isGlobal: false });
        let status = body.addOperand(OperandKind.Integer, I32, 0);
        let last: u32 = 0;
        for (const step of &steps) {
            const result = compiler.instances[*step].result;
            const list = last == 0 ? 0 as u32 : body.addList([last]);
            let dest: u32 = 0;
            last = 0;
            if (result != VOID && result != NEVER) {
                body.locals.push(Local { name: EMPTY, type: result, node: 0, mutable: false, temporary: false, needsDrop: false });
                body.places.push(Place { local: body.locals.length as u32 - 1, first: 0, count: 0, type: result, isGlobal: false });
                dest = body.places.length as u32 - 1;
                last = body.addOperand(OperandKind.Move, result, dest as u64);
                if (result == I32) { status = last; }
            }
            body.code.push(Instruction { op: Op.Call, kind: 0, dest: dest, a: *step, b: list, c: 0, node: compiler.instances[*step].node });
        }
        body.code.push(Instruction { op: Op.Assign, kind: 0, dest: 1, a: status, b: 0, c: 0, node: 0 });
        body.code.push(Instruction { op: Op.Return, kind: 0, dest: 0, a: 0, b: 0, c: 0, node: 0 });
        return body;
    }

    // Names

    private function addSymbol(self: &mut Program, name: String, section: Section, offset: usize, isExported: bool): u32 {
        self.file.symbols.push(ObjectSymbol { name: name, section: section, offset: offset, isExported: isExported });
        return self.file.symbols.length as u32 - 1;
    }

    private function nameOf(self: &Program, key: u64): String {
        const (kind, id) = (key >> 32, (key & 0xFFFFFFFF) as u32);
        if (kind == Symbol.Function as u64) { return `f${id}_${self.compiler.instances[id].name}`; }
        if (kind == Symbol.Destructor as u64) { return `destroy_${self.compiler.describe(id)}`; }
        if (kind == Symbol.Entry as u64) { return id == GLOBALS ? String.from("doom_globals") : id == RUN ? String.from("doom_run") : `doom_entry_${id}`; }
        if (kind == Symbol.Copy as u64) { return `copy_${id}`; }
        return `helper_${kind}_${id}`;
    }

    // Symbol of something that another file defines.
    private function foreignSymbol(self: &mut Program, key: u64): u32 {
        const known = self.foreign.get(key);
        if (known != null) { return *known!; }
        const (kind, id) = (key >> 32, (key & 0xFFFFFFFF) as u32);
        const name = kind == Symbol.Helper as u64 ? HELPERS[id] : self.compiler.text(self.compiler.ast.get(self.compiler.instances[id].node).a);
        const symbol = self.addSymbol(`${self.prefix}${name}`, Section.Elsewhere, 0, true);
        self.foreign.set(key, symbol);
        return symbol;
    }

    // Code

    private function join(self: &mut Program, chunks: &Vector<Chunk>): Vector<usize> {
        let size: usize = 0;
        for (const chunk of chunks) { size += chunk.code.length + chunk.texts.length + 16; }
        self.file.text.reserve(size);
        let starts = Vector<usize>.new();
        for (const chunk of chunks) {
            fillTo(&mut self.file.text, 16);
            const start = self.file.text.length;
            starts.push(start);
            self.file.text.append(&chunk.code);
            self.file.text.append(&chunk.texts);
            for (const routine of &chunk.routines) {
                const offset = start + routine.start as usize;
                self.places.set(routine.key, Target { section: Section.Text, offset: offset });
                const isMain = routine.key == symbolKey(Symbol.Entry, MAIN);
                const id = (routine.key & 0xFFFFFFFF) as u32;
                const isStart = self.isLibrary && routine.key == symbolKey(Symbol.Entry, GLOBALS);
                const isExported = isMain || isStart || routine.key >> 32 == Symbol.Function as u64 && self.compiler.instances[id].exported;
                const name = isMain ? `${self.prefix}main`
                    : isStart ? `${self.prefix}doom_initialize`
                    : isExported ? `${self.prefix}${self.compiler.text(self.compiler.ast.get(self.compiler.instances[id].node).a)}` : self.nameOf(routine.key);
                self.addSymbol(name, Section.Text, offset, isExported);
            }
        }
        for (const n of 0..chunks.length) {
            for (const link of &chunks[n].links) { self.resolve(starts[n] + link.at as usize, link); }
        }
        return starts;
    }

    private function describe(self: &mut Program, chunks: &Vector<Chunk>, starts: &Vector<usize>): void {
        const compiler = self.compiler;
        let describer = Describer.new(compiler, self.layouts, self.platform.processor == Processor.X86_64);
        for (const n of 0..chunks.length) { describer.add(&chunks[n].notes, starts[n]); }
        for (const id of 0..compiler.instances.length as u32) {
            const target = self.places.get(symbolKey(Symbol.Global, id));
            if (target == null) { continue; }
            describer.global(id, target!.section == Section.Data ? Origin.Data : Origin.Zero, target!.offset);
        }
        self.file.debug = describer.finish(self.file.text.length);
    }

    private function resolve(self: &mut Program, at: usize, link: &Link): void {
        const target = match (self.places.get(link.key)) {
            Some(found) => Some(*found),
            None => null,
        };
        if (target == null || target!.section != Section.Text) {
            const symbol = target == null ? self.foreignSymbol(link.key) : target!.section == Section.Data ? DATA : ZEROS;
            const addend = target == null ? 0 as usize : target!.offset;
            if (addend >= 16777216 / 2) { self.problem = String.from("more than eight megabytes of variables"); }
            self.file.textLinks.push(ObjectLink { at: at as u32, kind: link.kind, symbol: symbol, addend: addend as u64 });
            return;
        }
        const to = target!.offset;
        const distance = to as i64 - at as i64;
        if (self.platform.processor == Processor.X86_64) {
            // Both kinds end with the distance from the next instruction.
            if (distance >= 0x7FFFFFFF || distance < -0x7FFFFFFF) { self.problem = String.from("more than two gigabytes of code"); }
            self.patch(at, truncate<u32, i64>(distance - 4));
            return;
        }
        if (link.kind == LinkKind.Call) {
            if (distance >= 134217728 || distance < -134217728) { self.problem = String.from("more than 128 megabytes of code"); }
            self.patch(at, truncate<u32, i64>(distance >> 2) & 0x03FFFFFF);
            return;
        }
        // The section starts at a page, so the distance in pages is known.
        const pages = truncate<u32, i64>((to >> 12) as i64 - (at >> 12) as i64);
        self.patch(at, (pages & 3) << 29 | (pages >> 2 & 0x7FFFF) << 5);
        self.patch(at + 4, (to & 4095) as u32 << 10);
    }

    // Add bits to an instruction.
    private function patch(self: &mut Program, at: usize, bits: u32): void {
        for (const n of 0..4) { self.file.text[at + n] |= (bits >> (n * 8) as u32 & 255) as u8; }
    }

    // Data

    private function reserveData(self: &mut Program, size: usize, align: usize): usize {
        fillTo(&mut self.file.data, align.max(1));
        const start = self.file.data.length;
        self.file.data.resize(start + size, 0);
        return start;
    }

    private function globals(self: &mut Program): void {
        const compiler = self.compiler;
        for (const id of 0..compiler.instances.length as u32) {
            const instance = &compiler.instances[id];
            if (instance.kind != InstanceKind.Global || compiler.isForeignGlobal(id)) { continue; }
            const shape = self.layouts.of(instance.result);
            const key = symbolKey(Symbol.Global, id);
            const address = compiler.isComputed(id) ? *compiler.machine.computed.get(id)! : 0;
            if (address == 0) {
                const start = (self.file.zeroSize + shape.align - 1) / shape.align * shape.align;
                self.file.zeroSize = start + shape.size;
                self.places.set(key, Target { section: Section.Zero, offset: start });
                continue;
            }
            const start = self.reserveData(shape.size, shape.align);
            self.places.set(key, Target { section: Section.Data, offset: start });
            self.constant(instance.result, address, start);
        }
    }

    // Copy a value from the memory of the interpreter, whose layout is the
    // same except for addresses.
    private function constant(self: &mut Program, type: u32, address: u64, to: usize): void {
        const compiler = self.compiler;
        const size = self.layouts.size(type);
        const bytes = compiler.machine.view(address, size);
        for (const n of 0..size) { self.file.data[to + n] = bytes[n]; }
        if (bytes.every((byte) => *byte == 0)) { return; }
        const ty = compiler.types.get(type);
        const first = compiler.machine.word(address, size.min(8));
        match (ty.kind) {
            Str => {
                const length = compiler.machine.word(address + 8, 8) as usize;
                const start = self.file.data.length;
                self.file.data.append(compiler.machine.view(first, length));
                self.point(to, symbolKey(Symbol.Entry, WHOLE_DATA), start as u64);
            },
            Reference | Pointer | Slice => {
                const inner = compiler.types.argument(type, 0);
                const kind = compiler.types.kind(inner);
                if (kind == TypeKind.Dyn || kind == TypeKind.Void) { self.refuse(type); return; }
                self.block(inner, first, to);
            },
            Array => {
                const inner = compiler.types.argument(type, 0);
                if (!self.hasPointers(inner)) { return; }
                const step = self.layouts.size(inner);
                for (const n of 0..ty.data as usize) { self.constant(inner, address + (n * step) as u64, to + n * step); }
            },
            Tuple | Struct | Enum => {
                const variant = ty.kind == TypeKind.Enum ? compiler.knownVariant(address, type) : 0;
                const parts = compiler.shapes.partsOf(type, variant);
                for (const n of 0..parts.length) {
                    const offset = self.layouts.part(compiler, type, variant, n as u32);
                    self.constant(parts[n], address + offset as u64, to + offset);
                }
            },
            Function | ForeignFunction | Dyn => { self.refuse(type); },
            _ => {},
        }
    }

    private function hasPointers(self: &Program, type: u32): bool {
        const kind = self.compiler.types.kind(type);
        return !(kind <= TypeKind.F64 || kind == TypeKind.I128 || kind == TypeKind.U128);
    }

    private function refuse(self: &mut Program, type: u32): void {
        self.problem = `a value of type ${self.compiler.describe(type)} at compile time`;
    }

    private function point(self: &mut Program, at: usize, key: u64, addend: u64): void {
        for (const n of 0..8) { self.file.data[at + n] = 0; }
        self.pointers.push((at, key, addend));
    }

    // Store a block of the interpreter once and point into it.
    private function block(self: &mut Program, type: u32, address: u64, to: usize): void {
        const machine = &self.compiler.machine;
        const start = address >> 32 << 32;
        const size = self.layouts.size(type);
        const extent = machine.extent(address);
        const offset = (address - start) as usize;
        const key = symbolKey(Symbol.Constant, (start >> 32) as u32);
        if (extent == 0 || size == 0) {
            // Nothing is behind it, but references are never null.
            for (const n of 0..8) { self.file.data[to + n] = n == 0 ? 16 : 0; }
            return;
        }
        const known = self.blocks.get(start);
        const isSame = known == null || *known! == type;
        if (!isSame || offset % size != 0 || extent % size != 0) {
            self.problem = String.from("a value at compile time that points into the middle of another one");
            return;
        }
        if (known == null) {
            self.blocks.set(start, type);
            const place = self.reserveData(extent, self.layouts.of(type).align.max(8));
            self.places.set(key, Target { section: Section.Data, offset: place });
            if (self.hasPointers(type)) {
                for (const n of 0..extent / size) { self.constant(type, start + (n * size) as u64, place + n * size); }
            } else {
                const bytes = machine.view(start, extent);
                for (const n of 0..extent) { self.file.data[place + n] = bytes[n]; }
            }
        }
        self.point(to, key, offset as u64);
    }

    private function tables(self: &mut Program): void {
        const compiler = self.compiler;
        for (const id of 0..compiler.tables.length) {
            const methods = &compiler.tables[id].methods;
            const start = self.reserveData((methods.length + 1) * 8, 8);
            self.places.set(symbolKey(Symbol.Table, id as u32), Target { section: Section.Data, offset: start });
            for (const n of 0..methods.length) {
                if (methods[n] == NO_METHOD) { continue; }
                const kind = compiler.isTracked(methods[n]) ? Symbol.Receiver : Symbol.Function;
                self.point(start + n * 8, symbolKey(kind, methods[n]), 0);
            }
        }
    }

    // The list of tests for the runtime: name, function, message, and place.
    private function tests(self: &mut Program): void {
        const compiler = self.compiler;
        const start = self.reserveData(self.testCount() * 32 + 32, 8);
        self.places.set(symbolKey(Symbol.Entry, TESTS), Target { section: Section.Data, offset: start });
        let at = start;
        for (const id of 0..compiler.instances.length as u32) {
            if (compiler.instances[id].kind != InstanceKind.Test) { continue; }
            const node = compiler.ast.get(compiler.instances[id].node);
            self.pointToText(at, compiler.text(node.a));
            self.point(at + 8, symbolKey(Symbol.Function, id), 0);
            if (node.d != 0) { self.pointToText(at + 16, compiler.text(node.d - 1)); }
            self.pointToText(at + 24, &compiler.sources.place(node.start));
            at += 32;
        }
    }

    private function pointToText(self: &mut Program, at: usize, text: str): void {
        const start = self.file.data.length;
        self.file.data.append(text.bytes());
        self.file.data.push(0);
        self.point(at, symbolKey(Symbol.Entry, WHOLE_DATA), start as u64);
    }

    private function resolvePointers(self: &mut Program): void {
        for (const n of 0..self.pointers.length) {
            const (at, key, addend) = self.pointers[n];
            const target = match (self.places.get(key)) { Some(found) => Some(*found), None => null };
            const symbol = key == symbolKey(Symbol.Entry, WHOLE_DATA) ? DATA
                : target == null ? self.foreignSymbol(key)
                : match (target!.section) { Text => TEXT, Data => DATA, _ => ZEROS };
            const distance = addend + (target == null ? 0 : target!.offset as u64);
            for (const k of 0..8) { self.file.data[at + k] = (distance >> (k * 8) as u64 & 255) as u8; }
            self.file.dataLinks.push(ObjectLink { at: at as u32, kind: LinkKind.Address, symbol: symbol, addend: distance });
        }
    }
}

// The first symbols of a file name its sections.
const TEXT: u32 = 0;
const DATA: u32 = 1;
const ZEROS: u32 = 2;
export const TESTS: u32 = 7;
// Keys for the start of the data, which has no key of its own.
const WHOLE_DATA: u32 = 8;

// Translate a program to an object file. The error names what only the C
// compiler can translate. Debuggers can only follow programs that are described.
export function assemble(compiler: &mut Compiler, platform: Platform, main: u32 | null, tests: bool, isDescribed: bool, isOptimized: bool): Result<ObjectFile, String> {
    compiler.describeShapes();
    const layouts = compiler.layouts(platform);
    let program = Program {
        compiler: compiler, layouts: &layouts, platform: platform, prefix: platform.system == System.MacOs ? "_" : "", isLibrary: main == null && !tests,
        file: ObjectFile {
            text: Vector.new(), data: Vector.new(), zeroSize: 0, symbols: Vector.new(), textLinks: Vector.new(), dataLinks: Vector.new(), debug: DebugTables.new(),
        },
        places: Map.new(), foreign: Map.new(), pointers: Vector.new(), blocks: Map.new(), problem: String.new(),
    };
    program.addSymbol(String.from("doom_text"), Section.Text, 0, false);
    program.addSymbol(String.from("doom_data"), Section.Data, 0, false);
    program.addSymbol(String.from("doom_zeros"), Section.Zero, 0, false);
    program.globals();
    program.tables();
    if (tests) { program.tests(); }
    const chunks = isOptimized ? program.optimizeAll(main, tests) : program.translateAll(main, tests, isDescribed);
    for (const chunk of &chunks) { if (!chunk.problem.isEmpty()) { return Err(chunk.problem.clone()); } }
    const starts = program.join(&chunks);
    if (isDescribed) { program.describe(&chunks, &starts); }
    program.resolvePointers();
    if (!program.problem.isEmpty()) { return Err(program.problem.clone()); }
    return Ok(program.file);
}
