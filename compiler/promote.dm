// Takes variables out of memory.
//
// A slot whose address nobody keeps is divided into atoms, the parts that are
// read and written as one. Each atom becomes a variable, and each variable a
// value for every assignment to it. Where different assignments meet, a `Phi`
// chooses. Structs, slices, and optional values fall apart this way.
import { Do, End, Graph, NOTHING, NOWHERE, Paths, renamed, Type, Value } from "./graph.dm";
import { replace } from "std/memory";

// Slots with more bytes, or with more atoms, stay in memory.
const LARGEST: usize = 512;
const MOST_ATOMS: usize = 64;
// Variables that are handled at once, and how much memory that may take.
const BATCH: usize = 1024;
const MOST_ENTRIES: usize = 2000000;

// An atom of a slot.
struct Variable {
    slot: u32;
    offset: u32;
    size: u8;
    type: Type;
}

struct Promoter {
    graph: &mut Graph;
    paths: &Paths;
    isMemory: Vector<bool>;
    // For every byte of a slot, whether an atom starts there, and one more for
    // its end.
    cuts: Vector<Vector<bool>>;
    // Bytes of slots where a whole vector starts.
    isWide: Vector<Vector<bool>>;
    variables: Vector<Variable>;
    // The variable of each atom by the slot and the byte it starts at.
    at: Vector<Vector<u32>>;
    map: Vector<u32>;
    // The variables of this round.
    first: usize;
    count: usize;
    current: Vector<u32>;
    // New code of the current block.
    code: Vector<u32>;
    block: u32;
    zeros: [u32; 6];
}

// Whether a value is the address of a slot, which the first operand names.
function slotOf(graph: &Graph, id: u32): u32 { return graph.values[id].op == Do.Slot ? graph.values[id].a : NOWHERE; }

// Turn distances from a slot into addresses of the slot.
function findAddresses(graph: &mut Graph): void {
    for (const id of 1..graph.values.length as u32) {
        const value = graph.values[id];
        if (value.op != Do.Add || value.type != Type.Long) { continue; }
        const (left, right) = (graph.values[value.a], graph.values[value.b]);
        if (left.op != Do.Slot || right.op != Do.Constant) { continue; }
        graph.values[id] = Value { ...value, op: Do.Slot, a: left.a, b: 0, number: left.number + right.number };
    }
}

// Returns whether anything left memory.
export function promote(graph: &mut Graph, paths: &Paths): bool {
    if (graph.slots.isEmpty()) { return false; }
    findAddresses(graph);
    const slots = graph.slots.length;
    let work = Promoter {
        graph: graph, paths: paths, isMemory: Vector.filled(false, slots), cuts: Vector.new(), isWide: Vector.new(), variables: Vector.new(), at: Vector.new(), map: Vector.new(),
        first: 0, count: 0, current: Vector.new(), code: Vector.new(), block: 0, zeros: [0; 6],
    };
    work.survey();
    while (!work.divide()) {}
    work.number();
    if (work.variables.isEmpty()) { return false; }
    work.count = work.variables.length;
    work.expand();
    work.insertZeros();
    const most = (MOST_ENTRIES / work.graph.blocks.length).max(MOST_ATOMS).min(BATCH);
    let first: usize = 0;
    while (first < work.variables.length) {
        // The atoms of a slot stay together.
        let end = first;
        while (end < work.variables.length && (end - first < most || work.variables[end].slot == work.variables[end - 1].slot)) { end += 1; }
        work.first = first;
        work.count = end - first;
        work.map = Vector.filled(0 as u32, work.graph.values.length);
        work.build();
        work.graph.rename(&work.map);
        first = end;
    }
    return true;
}

extend Promoter {
    private function keep(self: &mut Promoter, id: u32): void {
        const slot = slotOf(self.graph, id);
        if (slot != NOWHERE) { self.isMemory[slot] = true; }
    }

    // Whether an access is inside of its slot, which then can leave memory.
    private function isInside(self: &Promoter, id: u32, distance: u64, size: u64): bool {
        const value = self.graph.values[id];
        const start = value.number.wrappingAdd(distance);
        return start <= LARGEST as u64 && start + size <= self.graph.slots[value.a].size as u64;
    }

    private function survey(self: &mut Promoter): void {
        for (const slot of 0..self.graph.slots.length) { if (self.graph.slots[slot].size > LARGEST) { self.isMemory[slot] = true; } }
        let inputs = Vector<u32>.new();
        for (const block of &self.paths.order) {
            for (const n of 0..self.graph.blocks[*block].code.length) {
                const id = self.graph.blocks[*block].code[n];
                const value = self.graph.values[id];
                match (value.op) {
                    Slot => {},
                    Load | Store => {
                        const isSimple = !value.isVolatile && (value.op == Do.Store ? value.c : value.b) == 0;
                        if (slotOf(self.graph, value.a) != NOWHERE && (!isSimple || !self.isInside(value.a, value.number, value.size as u64))) { self.keep(value.a); }
                        if (value.op == Do.Store) { self.keep(value.b); }
                    },
                    Copy | Clear => {
                        for (const other of [value.a, value.b]) {
                            if (slotOf(self.graph, *other) != NOWHERE && !self.isInside(*other, 0, value.number)) { self.keep(*other); }
                        }
                    },
                    _ => {
                        self.graph.inputs(id, &mut inputs);
                        for (const n of 0..inputs.length) { self.keep(inputs[n]); }
                    },
                }
            }
            const list = self.graph.blocks[*block].list;
            if (list != 0) { for (let n: usize = 1; n < self.graph.lists[list].length; n += 2) { const id = self.graph.lists[list][n]; self.keep(id); } }
            const test = self.graph.blocks[*block].test;
            self.keep(test);
        }
    }

    private function isVariable(self: &Promoter, id: u32): bool {
        const slot = slotOf(self.graph, id);
        return slot != NOWHERE && !self.isMemory[slot];
    }

    private function cut(self: &mut Promoter, id: u32, distance: u64, size: u64): void {
        if (!self.isVariable(id)) { return; }
        const (slot, start) = (self.graph.values[id].a, (self.graph.values[id].number + distance) as usize);
        self.cuts[slot][start] = true;
        self.cuts[slot][start + size as usize] = true;
    }

    // Find the atoms of all slots. Returns false if a slot has too many, and
    // the others need another look.
    private function divide(self: &mut Promoter): bool {
        self.cuts.clear();
        self.isWide.clear();
        for (const slot of 0..self.graph.slots.length) {
            self.cuts.push(self.isMemory[slot] ? Vector.new() : Vector.filled(false, self.graph.slots[slot].size + 1));
            self.isWide.push(self.isMemory[slot] ? Vector.new() : Vector.filled(false, self.graph.slots[slot].size + 1));
        }
        let copies = Vector<u32>.new();
        for (const block of &self.paths.order) {
            for (const n of 0..self.graph.blocks[*block].code.length) {
                const id = self.graph.blocks[*block].code[n];
                const value = self.graph.values[id];
                if (value.op == Do.Load || value.op == Do.Store) { self.cut(value.a, value.number, value.size as u64); }
                if (value.op != Do.Copy && value.op != Do.Clear) { continue; }
                self.cut(value.a, 0, value.number);
                if (value.op == Do.Clear) { continue; }
                self.cut(value.b, 0, value.number);
                if (self.isVariable(value.a) && self.isVariable(value.b)) { copies.push(id); }
            }
        }
        if (self.findWide(&copies)) { return false; }
        let isDone = false;
        while (!isDone) {
            while (self.share(&copies)) {}
            isDone = !self.refine();
        }
        let isFine = true;
        for (const slot of 0..self.cuts.length) {
            if ((0..self.cuts[slot].length).some((n) => self.isWide[slot][n] && (n + 1..n + 16).some((at) => self.cuts[slot][at]))) {
                self.isMemory[slot] = true;
                isFine = false;
                continue;
            }
            if (self.cuts[slot].iterate().filter((isCut) => *isCut).count() <= MOST_ATOMS + 1) { continue; }
            self.isMemory[slot] = true;
            isFine = false;
        }
        return isFine;
    }

    // Find the vectors in slots. Returns whether a slot has to stay in memory,
    // because somebody reads or writes a part of a vector.
    private function findWide(self: &mut Promoter, copies: &Vector<u32>): bool {
        let hasAny = false;
        for (const slot of 0..self.isWide.length) {
            if (!self.graph.slots[slot].hasVectors || self.isMemory[slot]) { continue; }
            hasAny = true;
            for (const at of (0..self.graph.slots[slot].size).stepBy(16)) { self.isWide[slot][at] = true; }
        }
        for (const isSmall of [false, true]) {
            for (const block of &self.paths.order) {
                for (const n of 0..self.graph.blocks[*block].code.length) {
                    const value = self.graph.values[self.graph.blocks[*block].code[n]];
                    if (value.op != Do.Load && value.op != Do.Store || (value.size < 16) != *isSmall || !self.isVariable(value.a)) { continue; }
                    const address = self.graph.values[value.a];
                    const at = (address.number + value.number) as usize;
                    if (!*isSmall) { self.isWide[address.a][at] = true; hasAny = true; continue; }
                    // Vectors that overlap it
                    if ((at - at.min(15)..at + value.size as usize).some((start) => self.isWide[address.a][start])) { self.isMemory[address.a] = true; }
                }
            }
            if (!hasAny) { return false; }
            while (!*isSmall && self.shareWide(copies)) {}
        }
        // The cuts of these slots do not matter to others any more.
        return (0..self.isWide.length).some((slot) => self.isMemory[slot] && !self.cuts[slot].isEmpty());
    }

    private function shareWide(self: &mut Promoter, copies: &Vector<u32>): bool {
        let isChanged = false;
        for (const id of copies) {
            const copy = self.graph.values[*id];
            const (to, from) = (self.graph.values[copy.a], self.graph.values[copy.b]);
            let n: usize = 0;
            while (n + 16 <= copy.number as usize) {
                const (left, right) = (to.number as usize + n, from.number as usize + n);
                n += 1;
                if (self.isWide[to.a][left] == self.isWide[from.a][right]) { continue; }
                self.isWide[to.a][left] = true;
                self.isWide[from.a][right] = true;
                isChanged = true;
            }
        }
        return isChanged;
    }

    // Both sides of a copy need the same atoms.
    private function share(self: &mut Promoter, copies: &Vector<u32>): bool {
        let isChanged = false;
        for (const id of copies) {
            const copy = self.graph.values[*id];
            const (to, from) = (self.graph.values[copy.a], self.graph.values[copy.b]);
            for (const n of 0..copy.number as usize + 1) {
                const (left, right) = (to.number as usize + n, from.number as usize + n);
                if (self.cuts[to.a][left] == self.cuts[from.a][right]) { continue; }
                self.cuts[to.a][left] = true;
                self.cuts[from.a][right] = true;
                isChanged = true;
            }
        }
        return isChanged;
    }

    // Divide atoms that do not fit into a register.
    private function refine(self: &mut Promoter): bool {
        let isChanged = false;
        for (const slot of 0..self.cuts.length) {
            const cuts = &mut self.cuts[slot];
            let start: usize = 0;
            while (start < cuts.length && !cuts[start]) { start += 1; }
            while (start + 1 < cuts.length) {
                let end = start + 1;
                while (end < cuts.length && !cuts[end]) { end += 1; }
                if (end == cuts.length) { break; }
                let size: usize = 8;
                if (self.isWide[slot][start] && start + 16 <= end) { size = 16; }
                while (size < 16 && (start % size != 0 || start + size > end)) { size /= 2; }
                if (start + size != end) { cuts[start + size] = true; isChanged = true; }
                start += size;
            }
        }
        return isChanged;
    }

    private function number(self: &mut Promoter): void {
        for (const slot of 0..self.cuts.length) {
            const cuts = &self.cuts[slot];
            let own = Vector.filled(NOWHERE, cuts.length);
            let start = NOWHERE as usize;
            for (const n of 0..cuts.length) {
                if (!cuts[n]) { continue; }
                // Nobody uses the space before the first cut.
                if (start != NOWHERE as usize) {
                    own[start] = self.variables.length as u32;
                    const size = n - start;
                    self.variables.push(Variable { slot: slot as u32, offset: start as u32, size: size as u8, type: size == 16 ? Type.Vector : size == 8 ? Type.Long : Type.Short });
                }
                start = n;
            }
            self.at.push(own);
        }
        // Atoms that hold a float stay one.
        for (const block of &self.paths.order) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if (value.op != Do.Load && value.op != Do.Store || !self.isVariable(value.a)) { continue; }
                const type = value.op == Do.Load ? value.type : self.graph.values[value.b].type;
                if (type != Type.Single && type != Type.Double) { continue; }
                const address = self.graph.values[value.a];
                const variable = self.at[address.a][(address.number + value.number) as usize];
                if (self.variables[variable].size == value.size) { self.variables[variable].type = type; }
            }
        }
    }

    // Variables

    private function isMine(self: &Promoter, variable: u32): bool { return variable as usize >= self.first && (variable as usize) < self.first + self.count; }

    // The atoms of a range, unless they belong to another round.
    private function atoms(self: &Promoter, id: u32, distance: u64, size: u64): Vector<u32> {
        let out = Vector<u32>.new();
        const address = self.graph.values[id];
        const end = (address.number + distance + size) as usize;
        let at = (address.number + distance) as usize;
        while (at < end) {
            const variable = self.at[address.a][at];
            if (self.isMine(variable)) { out.push(variable); }
            at += self.variables[variable].size as usize;
        }
        return out;
    }

    private function zero(self: &mut Promoter, type: Type): u32 {
        if (self.zeros[type as usize] == 0) {
            const op = type == Type.Short || type == Type.Long ? Do.Constant : Do.Float;
            self.zeros[type as usize] = self.graph.create(Value { ...NOTHING, op: op, type: type });
        }
        return self.zeros[type as usize];
    }

    private function put(self: &mut Promoter, value: Value): u32 {
        const id = self.graph.create(Value { ...value, block: self.block });
        self.code.push(id);
        return id;
    }

    // The same bits in another kind of register.
    private function converted(self: &mut Promoter, value: u32, type: Type): u32 {
        const from = self.graph.values[value].type;
        if (from == type) { return value; }
        match (from) {
            Single => { const bits = self.put(Value { ...NOTHING, op: Do.ToBits, type: Type.Short, a: value }); return self.converted(bits, type); },
            Double => { const bits = self.put(Value { ...NOTHING, op: Do.ToBits, type: Type.Long, a: value }); return self.converted(bits, type); },
            Short if (type == Type.Single) => { return self.put(Value { ...NOTHING, op: Do.FromBits, type: type, a: value }); },
            Long if (type == Type.Double) => { return self.put(Value { ...NOTHING, op: Do.FromBits, type: type, a: value }); },
            Short => {
                const wide = self.put(Value { ...NOTHING, op: Do.Extend, type: Type.Long, size: 4, a: value });
                return self.converted(wide, type);
            },
            _ => {
                const low = self.put(Value { ...NOTHING, op: Do.Narrow, type: Type.Short, a: value });
                return self.converted(low, type);
            },
        }
    }

    private function shifted(self: &mut Promoter, op: Do, value: u32, bytes: usize): u32 {
        const count = self.put(Value { ...NOTHING, op: Do.Constant, type: Type.Short, number: bytes as u64 * 8 });
        return self.put(Value { ...NOTHING, op: op, type: Type.Long, a: value, b: count });
    }

    private function read(self: &mut Promoter, variable: u32): u32 {
        const value = renamed(&self.map, self.current[variable as usize - self.first]);
        return value == 0 ? self.zero(self.variables[variable].type) : value;
    }

    private function write(self: &mut Promoter, variable: u32, value: u32): void {
        const own = self.converted(value, self.variables[variable].type);
        self.current[variable as usize - self.first] = own;
    }

    private function load(self: &mut Promoter, id: u32): void {
        const value = self.graph.values[id];
        const atoms = self.atoms(value.a, value.number, value.size as u64);
        if (atoms.isEmpty()) { self.code.push(id); return; }
        let result: u32 = 0;
        if (atoms.length == 1) {
            result = self.read(atoms[0]);
        } else {
            const start = self.variables[atoms[0]].offset;
            for (const atom of &atoms) {
                const variable = self.variables[*atom];
                const given = self.read(*atom);
                let piece = self.converted(given, Type.Long);
                piece = self.put(Value { ...NOTHING, op: Do.Extend, type: Type.Long, size: variable.size, a: piece });
                if (variable.offset == start) { result = piece; continue; }
                piece = self.shifted(Do.ShiftLeft, piece, (variable.offset - start) as usize);
                result = self.put(Value { ...NOTHING, op: Do.Or, type: Type.Long, a: result, b: piece });
            }
        }
        if (value.type == Type.Single || value.type == Type.Double || value.size >= 8 || value.size == 4 && value.type == Type.Short) {
            result = self.converted(result, value.type);
        } else {
            // Loading also extends.
            if (self.graph.values[result].type == Type.Single) { result = self.converted(result, Type.Short); }
            result = self.put(Value { ...NOTHING, op: Do.Extend, type: value.type, size: value.size, isSigned: value.isSigned, a: result });
        }
        self.map[id] = result;
    }

    private function store(self: &mut Promoter, id: u32): void {
        const value = self.graph.values[id];
        const atoms = self.atoms(value.a, value.number, value.size as u64);
        if (atoms.isEmpty()) { self.code.push(id); return; }
        const given = renamed(&self.map, value.b);
        if (atoms.length == 1) { self.write(atoms[0], given); return; }
        const whole = self.converted(given, Type.Long);
        const start = self.variables[atoms[0]].offset;
        for (const atom of &atoms) {
            const distance = (self.variables[*atom].offset - start) as usize;
            const piece = distance == 0 ? whole : self.shifted(Do.ShiftRightUnsigned, whole, distance);
            self.write(*atom, piece);
        }
    }

    // Divide copies into loads and stores of atoms.
    private function expand(self: &mut Promoter): void {
        for (const block of 0..self.graph.blocks.length as u32) {
            if (!self.paths.isReached(block)) { continue; }
            self.block = block;
            self.code.clear();
            const code = replace(&mut self.graph.blocks[block].code, Vector.new());
            let isChanged = false;
            for (const id of &code) {
                const value = self.graph.values[*id];
                const isCopy = value.op == Do.Copy && (self.isVariable(value.a) || self.isVariable(value.b));
                if (!isCopy && !(value.op == Do.Clear && self.isVariable(value.a))) { self.code.push(*id); continue; }
                isChanged = true;
                const own = self.isVariable(value.a) ? value.a : value.b;
                const atoms = self.atoms(own, 0, value.number);
                const start = self.graph.values[own].number;
                let values = Vector<u32>.new();
                for (const atom of &atoms) {
                    const variable = self.variables[*atom];
                    if (!isCopy) { const zero = self.zero(variable.type); values.push(zero); continue; }
                    const distance = variable.offset as u64 - start;
                    const loaded = self.put(Value { ...NOTHING, op: Do.Load, type: variable.type, size: variable.size, a: value.b, number: distance });
                    values.push(loaded);
                }
                for (const n of 0..atoms.length) {
                    const variable = self.variables[atoms[n]];
                    self.put(Value { ...NOTHING, op: Do.Store, size: variable.size, a: value.a, b: values[n], number: variable.offset as u64 - start });
                }
            }
            self.graph.blocks[block].code = isChanged ? self.code.clone() : code;
        }
    }

    private function isOwn(self: &Promoter, id: u32): bool {
        const op = self.graph.values[id].op;
        return (op == Do.Load || op == Do.Store) && self.isVariable(self.graph.values[id].a);
    }

    // Find out which variables each block needs from those before it.
    private function needs(self: &Promoter): Vector<Vector<u64>> {
        const words = (self.count + 63) / 64;
        const blocks = self.graph.blocks.length;
        let out = Vector<Vector<u64>>.new();
        let written = Vector<Vector<u64>>.new();
        for (const block of 0..blocks as u32) {
            let (used, set) = (Vector.filled(0 as u64, words), Vector.filled(0 as u64, words));
            if (self.paths.isReached(block)) {
                for (const id of &self.graph.blocks[block].code) {
                    if (!self.isOwn(*id)) { continue; }
                    const value = self.graph.values[*id];
                    for (const atom of self.atoms(value.a, value.number, value.size as u64).intoIterator()) {
                        const n = atom as usize - self.first;
                        const bit = 1 as u64 << (n % 64) as u64;
                        if (value.op == Do.Store) { set[n / 64] |= bit; } else { used[n / 64] |= bit & ~set[n / 64]; }
                    }
                }
            }
            out.push(used);
            written.push(set);
        }
        let isChanged = true;
        while (isChanged) {
            isChanged = false;
            for (let n = self.paths.order.length; n > 0; n -= 1) {
                const id = self.paths.order[n - 1];
                const block = &self.graph.blocks[id];
                for (const next of [block.yes, block.no]) {
                    if (block.end != End.Branch && (block.end != End.Jump || *next == block.no && *next != block.yes)) { continue; }
                    for (const word of 0..words) {
                        const more = out[*next][word] & ~written[id][word] & ~out[id][word];
                        if (more == 0) { continue; }
                        out[id][word] |= more;
                        isChanged = true;
                    }
                }
            }
        }
        return out;
    }

    // Replace the variables of this round by values.
    private function build(self: &mut Promoter): void {
        const needs = self.needs();
        let ends = Vector<Vector<u32>>.new();
        for (const _ of 0..self.graph.blocks.length) { ends.push(Vector.new()); }
        // Choices whose operands are not known yet: block, variable, and value.
        let open = Vector<(u32, usize, u32)>.new();
        for (const place of 0..self.paths.order.length) {
            const block = self.paths.order[place];
            self.block = block;
            self.code.clear();
            self.current = Vector.filled(0 as u32, self.count);
            let isReady = true;
            let befores = Vector<u32>.new();
            for (const before of &self.graph.blocks[block].from) {
                if (!self.paths.isReached(*before)) { continue; }
                befores.push(*before);
                if (self.paths.index[*before] as usize >= place) { isReady = false; }
            }
            if (isReady && befores.length == 1) {
                self.current = ends[befores[0]].clone();
            } else if (befores.length > 0) {
                for (const n of 0..self.count) {
                    if ((needs[block][n / 64] >> (n % 64) as u64 & 1) == 0) { continue; }
                    if (isReady) {
                        const first = ends[befores[0]][n];
                        if (befores.iterate().every((before) => ends[*before][n] == first)) { self.current[n] = first; continue; }
                    }
                    const choice = self.put(Value { ...NOTHING, op: Do.Phi, type: self.variables[self.first + n].type });
                    open.push((block, n, choice));
                    self.current[n] = choice;
                }
            }
            const code = replace(&mut self.graph.blocks[block].code, Vector.new());
            // Earlier rounds left their choices at the start.
            for (const id of &code) {
                if (!self.isOwn(*id)) { self.code.push(*id); } else if (self.graph.values[*id].op == Do.Load) { self.load(*id); } else { self.store(*id); }
            }
            self.graph.blocks[block].code = self.code.clone();
            ends[block] = self.current.clone();
        }
        for (const (block, n, choice) of &open) {
            let list = Vector<u32>.new();
            for (const before of 0..self.graph.blocks[*block].from.length) {
                const from = self.graph.blocks[*block].from[before];
                const value = self.paths.isReached(from) ? ends[from][*n] : 0;
                const other = value == 0 ? self.zero(self.variables[self.first + *n].type) : value;
                list.push(other);
            }
            const id = self.graph.addList(list);
            self.graph.values[*choice].list = id;
        }
        self.insertZeros();
    }

    // What nobody wrote is zero, at the start of the function.
    private function insertZeros(self: &mut Promoter): void {
        for (const zero of &self.zeros) {
            if (*zero == 0) { continue; }
            self.graph.values[*zero].block = 0;
            self.graph.blocks[0].code.insert(0, *zero);
        }
        self.zeros = [0; 6];
    }
}
