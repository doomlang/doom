// Splits the C code of a program into files that change as little as possible
// between builds, so that most object files come from the cache.
//
// Names of the emitter count types and functions, which would shift with every
// edit. Here they get numbers that follow from what they name. Every file only
// has the declarations that it uses, in an order that follows from its
// contents.
import { GENERATED } from "./cgen.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { Lent } from "./share.dm";
import { TypeKind } from "./types.dm";
import { mixHash } from "std/core/numbers";
import { Fingerprint } from "std/hash";
import { parallelMap } from "std/thread";

// What a generated name stands for.
export enum Symbol {
    // The name of a struct, and the struct itself.
    TypeName, Type,
    Function, Global, Destructor, Wrapper, Receiver, Table, Constant, Frame, Block,
    // A function of the runtime, and what is written for a whole program.
    Helper, Entry,
    // A function that the optimizer made for one of its uses.
    Copy,
}

export function symbolKey(kind: Symbol, id: u32): u64 {
    return (kind as u64) << 32 | id as u64;
}

// A piece of C code with the symbols it uses.
export struct Piece {
    key: u64;
    text: String;
    // Module that the code belongs to.
    module: u32;
    // Types whose fields the code uses without naming them.
    types: Vector<u32>;
}

// Bytes of C code in one file. Smaller files are compiled again faster, but
// each one costs the start of another C compiler.
const UNIT_SIZE: usize = 120000;
// Bytes of C code that one task renames.
const RANGE_SIZE: usize = 200000;

struct Reference {
    key: u64;
    // Whether a declared name is enough.
    isWeak: bool;
}

struct Renamed {
    text: String;
    references: Vector<Reference>;
}

struct Splitter {
    compiler: &Compiler;
    typeNumbers: Vector<u64>;
    instanceNumbers: Vector<u64>;
    // Exported and foreign functions keep their names.
    plain: Map<str, u32>;
    // Whether such a name could be mistaken for a generated one.
    isAmbiguous: bool;
    declarations: Map<u64, Renamed>;

    // Numbers

    private function nominal(self: &Splitter, node: u32): u64 {
        const module = &self.compiler.modules[self.compiler.owner(node)];
        return mixHash(numberFor(&module.path) ^ numberFor(self.compiler.text(self.compiler.ast.get(node).a)));
    }

    private function numberTypes(self: &mut Splitter): void {
        let used = Map<u64, bool>.new();
        for (const id of 0..self.compiler.types.list.length) {
            const type = self.compiler.types.list[id];
            const isNominal = type.kind == TypeKind.Struct || type.kind == TypeKind.Enum;
            let hash = mixHash(type.kind as u64 << 32 | (isNominal ? 0 : type.data as u64));
            if (isNominal || type.kind == TypeKind.Dyn && type.data != 0) { hash = mixHash(hash ^ self.nominal(type.data)); }
            for (const i of 0..type.count) {
                const inner = self.compiler.types.argument(id as u32, i);
                // Arguments come before the types that use them.
                hash = mixHash(hash ^ (inner as usize < id ? self.typeNumbers[inner] : inner as u64));
            }
            self.typeNumbers.push(claim(&mut used, hash));
        }
    }

    private function numberInstances(self: &mut Splitter): void {
        let used = Map<u64, bool>.new();
        for (const instance of &self.compiler.instances) {
            let hash = mixHash(numberFor(&self.compiler.modules[instance.module].path) ^ numberFor(&instance.name));
            if (instance.kind == InstanceKind.Closure || instance.kind == InstanceKind.Global) {
                hash = mixHash(hash ^ numberFor(self.compiler.sourceText(instance.node)));
            }
            for (const item of &instance.env.items) { hash = mixHash(hash ^ self.typeNumbers[item.type]); }
            for (const type of &instance.parameters) { hash = mixHash(hash ^ self.typeNumbers[*type]); }
            self.instanceNumbers.push(claim(&mut used, hash));
        }
    }

    private function numberOf(self: &Splitter, kind: Symbol, id: u32): u64 | null {
        const numbers = match (kind) {
            TypeName | Type | Destructor => &self.typeNumbers,
            Table | Constant => { return null; },
            _ => &self.instanceNumbers,
        };
        return id as usize < numbers.length ? Some(numbers[id]) : null;
    }

    // Text

    // Copy C code with the final names and note which symbols it uses.
    private function rename(self: &Splitter, text: str): Renamed {
        const bytes = text.bytes();
        let out = String.new();
        out.reserve(text.length + text.length / 4);
        let references = Vector<Reference>.new();
        let copied: usize = 0;
        let at: usize = 0;
        while (at < bytes.length) {
            const byte = bytes[at];
            if (byte == '"') {
                at += 1;
                while (bytes[at] != '"') { at += bytes[at] == '\\' ? 2 : 1; }
                at += 1;
                continue;
            }
            if (!isLetter(byte)) {
                // Digits and the letters after them are numbers.
                if (byte >= '0' && byte <= '9') {
                    while (at < bytes.length && isPart(bytes[at])) { at += 1; }
                } else {
                    at += 1;
                }
                continue;
            }
            const start = at;
            let digits = at;
            let id: u64 = 0;
            at += 1;
            if (byte == 't' && text[start..].startsWith("table")) { at += 4; }
            digits = at;
            while (at < bytes.length && bytes[at] >= '0' && bytes[at] <= '9' && id < 0xFFFFFFFF) {
                id = id * 10 + (bytes[at] - '0') as u64;
                at += 1;
            }
            const numberEnd = at;
            while (at < bytes.length && isPart(bytes[at])) { at += 1; }
            const isNumbered = numberEnd > digits && (numberEnd == at || bytes[numberEnd] == '_');
            if (!isNumbered || self.isAmbiguous) {
                const known = self.plain.get(text[start..at]);
                if (known != null) {
                    references.push(Reference { key: symbolKey(Symbol.Function, *known!), isWeak: false });
                    continue;
                }
                if (!isNumbered) { continue; }
            }
            const kind = symbolOf(byte, digits - start);
            if (kind == null) { continue; }
            const isWeak = at < bytes.length && bytes[at] == '*' || at + 1 < bytes.length && bytes[at] == ' ' && bytes[at + 1] == '*';
            references.push(Reference { key: symbolKey(kind!, id as u32), isWeak: isWeak });
            const number = self.numberOf(kind!, id as u32);
            if (number == null) { continue; }
            out.push(text[copied..digits]);
            out.push(`${number!}`);
            copied = numberEnd;
        }
        out.push(text[copied..]);
        return Renamed { text: out, references: references };
    }
}

extend Splitter {
    // Rename many pieces with several threads.
    private function renameAll(self: &Splitter, pieces: &Vector<Piece>): Vector<Renamed> {
        let ranges = Vector<(usize, usize)>.new();
        let first: usize = 0;
        let size: usize = 0;
        for (const i of 0..pieces.length) {
            size += pieces[i].text.length;
            if (size < RANGE_SIZE && i + 1 < pieces.length) { continue; }
            ranges.push((first, i + 1));
            first = i + 1;
            size = 0;
        }
        const (lent, input) = (Lent.new(self), Lent.new(pieces));
        let out = Vector<Renamed>.withCapacity(pieces.length);
        const parts = parallelMap(&ranges, (range) => {
            let done = Vector<Renamed>.withCapacity(range.1 - range.0);
            for (const i of range.0..range.1) { done.push(lent.get().rename(&input.get()[i].text)); }
            return done;
        });
        for (const part of parts.intoIterator()) { out.pushAll(part); }
        return out;
    }
}

// A file that is being written.
struct Unit {
    splitter: &Splitter;
    // Symbols that were declared.
    done: Map<u64, bool>;
    names: String;
    definitions: String;

    // Declare a symbol after everything that its declaration needs.
    private function require(self: &mut Unit, key: u64, isWeak: bool): void {
        const id = (key & 0xFFFFFFFF) as u32;
        if (key >> 32 == Symbol.Type as u64) {
            const name = symbolKey(Symbol.TypeName, id);
            if (self.splitter.declarations.has(name)) {
                if (!self.done.has(name)) {
                    self.done.set(name, true);
                    self.names.push(&self.splitter.declarations.get(name)!.text);
                }
                if (isWeak) { return; }
            }
        }
        if (self.done.has(key)) { return; }
        self.done.set(key, true);
        const count = match (self.splitter.declarations.get(key)) {
            Some(found) => found.references.length,
            None => { return; },
        };
        const isPrototype = key >> 32 == Symbol.Type as u64 && self.splitter.compiler.types.kind(id) == TypeKind.ForeignFunction;
        for (const i of 0..count) {
            const reference = self.splitter.declarations.get(key)!.references[i];
            if (reference.key != key) { self.require(reference.key, reference.isWeak || isPrototype); }
        }
        self.definitions.push(&self.splitter.declarations.get(key)!.text);
    }

    function write(splitter: &Splitter, bodies: &Vector<&Renamed>, types: &Vector<&Piece>, tail: &Renamed | null): String {
        let file = Unit {
            splitter: splitter, done: Map.new(), names: GENERATED.toString(),
            definitions: String.new(),
        };
        file.fill(bodies, types, tail);
        let out = file.names.clone();
        out.push(&file.definitions);
        for (const body of bodies) { out.push(&body.text); }
        if (tail != null) { out.push(&tail!.text); }
        return out;
    }

    private function fill(self: &mut Unit, bodies: &Vector<&Renamed>, types: &Vector<&Piece>, tail: &Renamed | null): void {
        for (const body of bodies) { self.requireAll(*body); }
        for (const piece of types) {
            for (const type of &piece.types) { self.require(symbolKey(Symbol.Type, *type), false); }
        }
        if (tail != null) { self.requireAll(tail!); }
    }

    private function requireAll(self: &mut Unit, code: &Renamed): void {
        for (const reference of &code.references) { self.require(reference.key, reference.isWeak); }
    }
}

// Hashes for maps differ in every run, and these must not.
function numberFor(text: str): u64 {
    let state = Fingerprint.new();
    state.update(text.bytes());
    return state.finish()[0];
}

// Take a number that is not in use yet. They have at most 13 digits.
function claim(used: &mut Map<u64, bool>, hash: u64): u64 {
    let number = hash >> 24;
    while (used.has(number)) { number += 1; }
    used.set(number, true);
    return number;
}

function isLetter(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte == '_';
}

function isPart(byte: u8): bool {
    return isLetter(byte) || byte >= '0' && byte <= '9';
}

function symbolOf(letter: u8, length: usize): Symbol | null {
    if (length > 1) { return Symbol.Table; }
    return match (letter) {
        'T' => Some(Symbol.Type),
        'f' => Some(Symbol.Function),
        'g' => Some(Symbol.Global),
        'd' => Some(Symbol.Destructor),
        'w' => Some(Symbol.Wrapper),
        't' => Some(Symbol.Receiver),
        'c' => Some(Symbol.Constant),
        'R' | 'y' => Some(Symbol.Frame),
        'E' | 'x' => Some(Symbol.Block),
        _ => null,
    };
}

// Whether a name looks like a generated one, such as "f12" or "f12_name".
function looksGenerated(name: str): bool {
    const bytes = name.bytes();
    let at: usize = name.startsWith("table") ? 5 : 1;
    const first = at;
    while (at < bytes.length && bytes[at] >= '0' && bytes[at] <= '9') { at += 1; }
    return at > first && (at == bytes.length || bytes[at] == '_');
}

struct Part {
    unit: u64;
    order: u64;
    index: usize;
}

// `declarations` holds what files can share, `pieces` the definitions of
// functions, and `tail` everything else.
export function splitProgram(compiler: &Compiler, declarations: &Vector<Piece>, pieces: &Vector<Piece>, tail: str): Vector<String> {
    let splitter = Splitter {
        compiler: compiler,
        typeNumbers: Vector.new(),
        instanceNumbers: Vector.new(),
        plain: Map.new(),
        isAmbiguous: false,
        declarations: Map.new(),
    };
    splitter.numberTypes();
    splitter.numberInstances();
    for (const id of 0..compiler.instances.length) {
        const instance = &compiler.instances[id];
        if (!instance.exported) { continue; }
        const name = compiler.text(compiler.ast.get(instance.node).a);
        splitter.plain.set(name, id as u32);
        if (looksGenerated(name)) { splitter.isAmbiguous = true; }
    }
    const declared = splitter.renameAll(declarations);
    let at: usize = 0;
    for (const code of declared.intoIterator()) {
        splitter.declarations.set(declarations[at].key, code);
        at += 1;
    }

    // Files belong to modules. Large modules have several, and small ones
    // share some.
    let sizes = Vector<usize>.new();
    sizes.resize(compiler.modules.length, 0);
    let small: usize = 0;
    for (const piece of pieces) { sizes[piece.module] += piece.text.length; }
    for (const size of &sizes) { if (*size < UNIT_SIZE / 2) { small += *size; } }
    let parts = Vector<Part>.new();
    const renamed = splitter.renameAll(pieces);
    for (const index of 0..pieces.length) {
        const piece = &pieces[index];
        const id = (piece.key & 0xFFFFFFFF) as u32;
        const kind = piece.key >> 32;
        const order = mixHash(kind << 60 ^ (kind == Symbol.Destructor as u64 ? splitter.typeNumbers[id] : splitter.instanceNumbers[id]));
        const module = numberFor(&compiler.modules[piece.module].path);
        const size = sizes[piece.module];
        const isSmall = size < UNIT_SIZE / 2;
        const files = powerAbove((isSmall ? small : size) / UNIT_SIZE + 1);
        const unit = isSmall ? module % files : mixHash(module ^ order % files) | 1 << 63;
        parts.push(Part { unit: unit, order: order, index: index });
    }
    parts.sortBy((a, b) => a.unit == b.unit ? a.order.compare(&b.order) : a.unit.compare(&b.unit));

    // Each file is a range of parts.
    let files = Vector<(usize, usize)>.new();
    let first: usize = 0;
    for (const next of 1..parts.length + 1) {
        if (next < parts.length && parts[next].unit == parts[first].unit) { continue; }
        if (first < parts.length) { files.push((first, next)); }
        first = next;
    }
    const end = splitter.rename(tail);
    const isSingle = files.length <= 1;
    const (lent, code, sources, order, last) = (Lent.new(&splitter), Lent.new(&renamed), Lent.new(pieces), Lent.new(&parts), Lent.new(&end));
    let out = parallelMap(&files, (file) => {
        let bodies = Vector<&Renamed>.new();
        let types = Vector<&Piece>.new();
        for (const part of order.get()[file.0..file.1]) {
            bodies.push(&code.get()[part.index]);
            types.push(&sources.get()[part.index]);
        }
        return Unit.write(lent.get(), &bodies, &types, isSingle ? Some(last.get()) : null);
    });
    if (!isSingle || parts.isEmpty()) { out.push(Unit.write(&splitter, &Vector.new(), &Vector.new(), &end)); }
    return out;
}

function powerAbove(count: usize): u64 {
    let power: u64 = 1;
    while (power < count as u64) { power *= 2; }
    return power;
}
