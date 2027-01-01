// Lets loops work on several numbers at once.
//
// A loop that only reads and writes the next place of some lists can take 16
// bytes at a time. A copy of it does that as long as there is enough left, and
// the original finishes the rest. This only works if no list overlaps with one
// that the loop writes, which the program finds out when it runs.
import { conditionFrom, Do, End, Graph, isFixed, Loops, NOTHING, Paths, Type, Value } from "./graph.dm";
import { entrance } from "./loops.dm";
import { Condition, LaneWork, Machine, opposite } from "./machine.dm";
import { EXACT } from "./simplify.dm";

// More values need more registers than there are.
const MOST_VALUES: usize = 24;
// Vectors for each round, if the loop is small.
const PARTS: u32 = 2;
const SMALL: usize = 10;
const MOST_TESTS: usize = 6;

struct Access {
    id: u32;
    address: u32;
    offset: u64;
    isStore: bool;
}

struct Vectorizer {
    graph: &mut Graph;
    asm: &dyn Machine;
    block: u32;
    counter: u32;
    next: u32;
    // Bytes of every number
    size: u8;
    isFloat: bool;
    accesses: Vector<Access>;
    // Choices that add up numbers, and the sums.
    sums: Vector<(u32, u32)>;
    // Values that become vectors, in any order.
    values: Vector<u32>;
}

// Returns whether any loop changed.
export function vectorize(graph: &mut Graph, asm: &dyn Machine): bool {
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    let isChanged = false;
    for (const loop of &loops.list) { if (loop.blocks.length == 1 && rewrite(graph, asm, loop.header)) { isChanged = true; } }
    return isChanged;
}

function rewrite(graph: &mut Graph, asm: &dyn Machine, block: u32): bool {
    const source = &graph.blocks[block];
    if (source.end != End.Branch || source.yes == source.no || source.from.length != 2) { return false; }
    const test = graph.values[source.test];
    if (test.op != Do.Compare || test.size != 8) { return false; }
    const condition = source.yes == block ? conditionFrom(test.kind) : opposite(conditionFrom(test.kind));
    const (next, end) = (test.a, test.b);
    const isSame = (id: u32): bool => isFixed(graph.values[id].op) || graph.values[id].block != block;
    const step = graph.values[next];
    if (condition != Condition.Below || !isSame(end) || step.op != Do.Add || step.kind != EXACT || step.isSigned) { return false; }
    const distance = graph.values[step.b];
    if (distance.op != Do.Constant || distance.number != 1) { return false; }
    const counter = graph.values[step.a];
    if (counter.op != Do.Phi || counter.block != block) { return false; }
    const index = step.a;
    let work = Vectorizer { graph: graph, asm: asm, block: block, counter: index, next: next, size: 0, isFloat: false, accesses: Vector.new(), sums: Vector.new(), values: Vector.new() };
    if (!work.collect() || !work.understand()) { return false; }
    return work.write(end);
}

extend Vectorizer {
    private function isSame(self: &Vectorizer, id: u32): bool { return isFixed(self.graph.values[id].op) || self.graph.values[id].block != self.block; }

    // A number that grows by one in every round.
    private function isIndex(self: &Vectorizer, id: u32, depth: u32): bool {
        if (id == self.counter) { return true; }
        const value = self.graph.values[id];
        if (depth == 0 || value.type != Type.Long || self.isSame(id)) { return false; }
        if (value.op == Do.Subtract) { return self.isSame(value.b) && self.isIndex(value.a, depth - 1); }
        if (value.op != Do.Add) { return false; }
        return self.isSame(value.b) ? self.isIndex(value.a, depth - 1) : self.isSame(value.a) && self.isIndex(value.b, depth - 1);
    }

    // An address that grows by the size of a number in every round.
    private function isAddress(self: &Vectorizer, id: u32, size: u8, depth: u32): bool {
        if (size == 1 && self.isIndex(id, 4)) { return true; }
        const value = self.graph.values[id];
        if (depth == 0 || self.isSame(id)) { return false; }
        if (value.op == Do.ShiftLeft) {
            const count = self.graph.values[value.b];
            return count.op == Do.Constant && count.number == size.trailingZeros() as u64 && self.isIndex(value.a, 4);
        }
        if (value.op != Do.Add) { return false; }
        return self.isSame(value.b) ? self.isAddress(value.a, size, depth - 1) : self.isSame(value.a) && self.isAddress(value.b, size, depth - 1);
    }

    // Find what the loop reads and writes. Everything else may have no effect.
    private function collect(self: &mut Vectorizer): bool {
        for (const id of &self.graph.blocks[self.block].code) {
            const value = self.graph.values[*id];
            match (value.op) {
                Load | Store => {
                    if (value.isVolatile || self.size != 0 && self.size != value.size || value.size > 8 || !self.isAddress(value.a, value.size, 4)) { return false; }
                    self.size = value.size;
                    self.accesses.push(Access { id: *id, address: value.a, offset: value.number, isStore: value.op == Do.Store });
                },
                Phi => {
                    if (*id == self.counter) { continue; }
                    const way = self.graph.blocks[self.block].from.iterate().findIndex((from) => *from == self.block) ?? return false;
                    self.sums.push((*id, self.graph.lists[value.list][way]));
                },
                Copy | Clear | AddChecked | SubtractChecked | MultiplyChecked | Call | CallPointer | Result | TrapIf | TrapIndex | Trap | Atomic | Fence => { return false; },
                _ => {},
            }
        }
        return self.size != 0;
    }

    // Whether every value that matters can be a vector.
    private function understand(self: &mut Vectorizer): bool {
        for (const access of self.accesses.clone().intoIterator()) {
            const value = self.graph.values[access.id];
            if (access.isStore && !self.isData(value.b)) { return false; }
        }
        for (const (choice, sum) of self.sums.clone().intoIterator()) {
            const (given, value) = (self.graph.values[choice], self.graph.values[sum]);
            // Floats would give another result in another order.
            const isPlain = value.op == Do.Add && given.type == value.type && (given.type == Type.Long && self.size == 8 || given.type == Type.Short && self.size == 4);
            if (!isPlain || (value.a == choice) == (value.b == choice) || !self.isOnlyUse(choice, sum) || self.usesInside(sum) > 1) { return false; }
            if (!self.isData(value.a == choice ? value.b : value.a)) { return false; }
        }
        const isUseful = !self.sums.isEmpty() || self.accesses.iterate().some((access) => access.isStore);
        return isUseful && self.values.length <= MOST_VALUES;
    }

    private function usesInside(self: &Vectorizer, id: u32): usize {
        let count: usize = 0;
        let inputs = Vector<u32>.new();
        for (const other of &self.graph.blocks[self.block].code) {
            self.graph.inputs(*other, &mut inputs);
            for (const input of &inputs) { if (*input == id) { count += 1; } }
        }
        return count + (self.graph.blocks[self.block].test == id ? 1 : 0);
    }

    private function isOnlyUse(self: &Vectorizer, id: u32, user: u32): bool {
        let inputs = Vector<u32>.new();
        self.graph.inputs(user, &mut inputs);
        return inputs.contains(&id) && self.usesInside(id) == 1;
    }

    // What an instruction does with each number. Only the lower bytes of
    // integers matter, which depend on nothing else.
    private function workOf(self: &Vectorizer, value: Value): LaneWork | null {
        const isFloat = value.type == Type.Single && self.size == 4 || value.type == Type.Double && self.size == 8;
        const isInteger = value.type == Type.Long && self.size == 8 || value.type == Type.Short && self.size <= 4;
        const work = match (value.op) {
            Add if (isInteger) => LaneWork.Add,
            Subtract if (isInteger) => LaneWork.Subtract,
            Multiply if (isInteger) => LaneWork.Multiply,
            And if (isInteger) => LaneWork.And,
            Or if (isInteger) => LaneWork.Or,
            Xor if (isInteger) => LaneWork.Xor,
            FloatAdd if (isFloat) => LaneWork.FloatAdd,
            FloatSubtract if (isFloat) => LaneWork.FloatSubtract,
            FloatMultiply if (isFloat) => LaneWork.FloatMultiply,
            FloatDivide if (isFloat) => LaneWork.FloatDivide,
            _ => { return null; },
        };
        return self.asm.hasLanes(work, self.size as usize) ? Some(work) : null;
    }

    private function isData(self: &mut Vectorizer, id: u32): bool {
        if (self.values.contains(&id)) { return true; }
        const value = self.graph.values[id];
        if (self.isSame(id)) {
            const isWide = value.type == Type.Double || value.type == Type.Long;
            return value.type != Type.Vector && isWide == (self.size == 8);
        }
        if (value.op == Do.Load) { self.values.push(id); return true; }
        // Shorter numbers are extended for the processor.
        if (value.op == Do.Extend && value.type == Type.Short && value.size >= self.size) { return self.isData(value.a); }
        if (self.workOf(value) == null || !self.isData(value.a) || !self.isData(value.b)) { return false; }
        self.values.push(id);
        return true;
    }

    // Write the new loop

    private function write(self: &mut Vectorizer, end: u32): bool {
        const block = self.block;
        const before = entrance(self.graph, block, (other) => other == block);
        const entry = self.graph.blocks[block].from.iterate().findIndex((from) => *from == before) ?? return false;
        const first = self.graph.lists[self.graph.values[self.counter].list][entry];
        const parts = self.values.length <= SMALL ? PARTS : 1;
        const count = (16 / self.size) as u64 * parts as u64;
        const width = 16 * parts as u64;

        // Two addresses are far enough apart if neither is less than a vector
        // behind the other.
        let starts = Map<u32, u32>.new();
        starts.set(self.counter, first);
        let tests = Vector<u32>.new();
        let compared = Vector<(u32, u64, u32, u64)>.new();
        for (const store of self.accesses.clone().intoIterator()) {
            if (!store.isStore) { continue; }
            for (const other of self.accesses.clone().intoIterator()) {
                const isOne = other.address == store.address && other.offset == store.offset;
                if (isOne || other.isStore && other.id < store.id) { continue; }
                const key = (store.address, store.offset, other.address, other.offset);
                if (compared.contains(&key)) { continue; }
                if (compared.length >= MOST_TESTS) { return false; }
                compared.push(key);
                const left = self.copyIndex(store.address, before, &mut starts);
                const right = self.copyIndex(other.address, before, &mut starts);
                const away = self.add(before, Do.Subtract, left, right);
                const more = self.number(before, store.offset.wrappingSub(other.offset).wrappingAdd(width - 1));
                const shifted = self.add(before, Do.Add, away, more);
                const least = self.number(before, width * 2 - 1);
                tests.push(self.compare(before, Condition.AboveEqual, shifted, least));
            }
        }
        const counts = self.number(before, count);
        const room = self.add(before, Do.Subtract, end, first);
        tests.push(self.compare(before, Condition.Below, counts, room));
        let all = self.compare(before, Condition.Below, first, end);
        for (const test of &tests) { all = self.graph.append(before, Value { ...NOTHING, op: Do.And, type: Type.Short, a: all, b: *test }); }
        // At least one round is left for the original.
        const limit = self.add(before, Do.Subtract, end, counts);

        const loop = self.graph.addBlock();
        const after = self.graph.addBlock();
        const index = self.graph.append(loop, Value { ...NOTHING, op: Do.Phi, type: Type.Long });
        let indices = Map<u32, u32>.new();
        indices.set(self.counter, index);
        // The vectors for each value
        let made = Map<(u32, u32), u32>.new();
        let totals = Vector<(u32, u32)>.new();
        for (const (choice, _) of self.sums.clone().intoIterator()) {
            const zero = self.graph.append(before, Value { ...NOTHING, op: Do.Constant, type: self.graph.values[choice].type });
            const empty = self.graph.append(before, Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: self.size, a: zero });
            for (const part of 0..parts) {
                const list = self.graph.addList([empty, 0].toVector());
                const total = self.graph.append(loop, Value { ...NOTHING, op: Do.Phi, type: Type.Vector, list: list });
                made.set((choice, part), total);
            }
        }
        for (const id of self.graph.blocks[block].code.clone().intoIterator()) {
            const value = self.graph.values[id];
            const isTotal = self.sums.iterate().some((item) => item.1 == id);
            if (value.op == Do.Store || self.values.contains(&id) || isTotal) {
                for (const part of 0..parts) {
                    let own: u32 = 0;
                    if (value.op == Do.Load || value.op == Do.Store) {
                        const address = self.copyIndex(value.a, loop, &mut indices);
                        const data = value.op == Do.Store ? self.vectorOf(value.b, part, before, &mut made) : 0;
                        own = self.graph.append(loop, Value {
                            ...NOTHING, op: value.op, type: value.op == Do.Store ? Type.None : Type.Vector, size: 16, a: address, b: data, number: value.number + 16 * part as u64,
                            node: value.node,
                        });
                    } else {
                        const (left, right) = (self.vectorOf(value.a, part, before, &mut made), self.vectorOf(value.b, part, before, &mut made));
                        const kind = isTotal ? LaneWork.Add : self.workOf(value)!;
                        own = self.graph.append(loop, Value { ...NOTHING, op: Do.Lanes, type: Type.Vector, kind: kind as u8, size: self.size, a: left, b: right });
                    }
                    made.set((id, part), own);
                }
            }
        }
        const step = self.number(loop, count);
        const next = self.graph.append(loop, Value { ...NOTHING, op: Do.Add, kind: EXACT, type: Type.Long, a: index, b: step });
        const indexList = self.graph.addList([first, next].toVector());
        self.graph.values[index].list = indexList;
        const goesOn = self.compare(loop, Condition.Below, next, limit);
        self.graph.branch(loop, goesOn, loop, after);
        self.graph.blocks[loop].from = [before, loop].toVector();

        // Add up the parts, and give everything to the original.
        for (const (choice, sum) of self.sums.clone().intoIterator()) {
            let total: u32 = 0;
            for (const part of 0..parts) {
                const (start, last) = (*made.get(&(choice, part))!, *made.get(&(sum, part))!);
                const list = self.graph.values[start].list;
                self.graph.lists[list][1] = last;
                total = total == 0 ? last : self.graph.append(after, Value { ...NOTHING, op: Do.Lanes, type: Type.Vector, kind: LaneWork.Add as u8, size: self.size, a: total, b: last });
            }
            const type = self.graph.values[choice].type;
            const added = self.graph.append(after, Value { ...NOTHING, op: Do.SumLanes, type: type, size: self.size, a: total });
            const given = self.graph.lists[self.graph.values[choice].list][entry];
            totals.push((choice, self.graph.append(after, Value { ...NOTHING, op: Do.Add, type: type, a: added, b: given })));
        }
        totals.push((self.counter, next));
        self.graph.blocks[after].from.push(loop);
        self.graph.jump(after, block);
        self.graph.blocks[block].from.push(after);
        for (const (choice, value) of &totals) { const list = self.graph.values[*choice].list; self.graph.lists[list].push(*value); }
        self.graph.branch(before, all, loop, block);
        return true;
    }

    private function add(self: &mut Vectorizer, block: u32, op: Do, a: u32, b: u32): u32 {
        return self.graph.append(block, Value { ...NOTHING, op: op, type: Type.Long, a: a, b: b });
    }

    private function number(self: &mut Vectorizer, block: u32, value: u64): u32 { return self.graph.append(block, Value { ...NOTHING, op: Do.Constant, type: Type.Long, number: value }); }

    private function compare(self: &mut Vectorizer, block: u32, condition: Condition, a: u32, b: u32): u32 {
        return self.graph.append(block, Value { ...NOTHING, op: Do.Compare, type: Type.Short, kind: condition as u8, size: 8, a: a, b: b });
    }

    // A copy of an index or an address for another counter.
    private function copyIndex(self: &mut Vectorizer, id: u32, block: u32, known: &mut Map<u32, u32>): u32 {
        if (known.get(&id) is Some(found)) { return *found; }
        if (self.isSame(id)) { return id; }
        const value = self.graph.values[id];
        const (left, right) = (self.copyIndex(value.a, block, known), self.copyIndex(value.b, block, known));
        const own = self.graph.append(block, Value { ...value, a: left, b: right });
        known.set(id, own);
        return own;
    }

    private function vectorOf(self: &mut Vectorizer, id: u32, part: u32, before: u32, made: &mut Map<(u32, u32), u32>): u32 {
        if (made.get(&(id, part)) is Some(found)) { return *found; }
        const value = self.graph.values[id];
        if (!self.isSame(id)) { return self.vectorOf(value.a, part, before, made); }
        // The same number in every place, for all parts
        if (made.get(&(id, 0)) is Some(found)) { return *found; }
        const own = self.graph.append(before, Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: self.size, a: id });
        made.set((id, 0), own);
        return own;
    }
}
