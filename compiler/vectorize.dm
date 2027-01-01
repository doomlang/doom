// Lets loops work on several numbers at once.
//
// A loop that only reads and writes the next place of some lists can take 16
// bytes at a time. A copy of it does that as long as there is enough left, and
// the original finishes the rest. This only works if no list overlaps with one
// that the loop writes, which the program finds out when it runs.
//
// Conditions become masks, in which all bits of a number are set if it is true.
// Sums that stop the program when they do not fit are tested once for each
// vector, before the loop writes any of it. If one does not fit, the original
// goes on from there and stops at the right number.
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
// How far to look for what the upper bytes of a number are.
const FAR: u32 = 4;
const ALL: u64 = 0xFFFFFFFFFFFFFFFF;

struct Access {
    id: u32;
    address: u32;
    offset: u64;
    isStore: bool;
}

// A number that grows by something in every round.
struct Total {
    // The value at the start of a round, and that at its end
    choice: u32;
    sum: u32;
    // What to add, or 0 for a fixed number if a condition holds
    addend: u32;
    condition: u32;
    // The condition has to be wrong instead.
    isOpposite: bool;
    step: u64;
    // The sum has 8 bytes, and what it adds has fewer.
    isWide: bool;
    isSigned: bool;
    // To add, or to take the smaller or larger number
    work: LaneWork;
}

struct Vectorizer {
    graph: &mut Graph;
    asm: &dyn Machine;
    block: u32;
    counter: u32;
    next: u32;
    // Bytes of every number
    size: u8;
    accesses: Vector<Access>;
    // Every `Phi` with its value for the next round, and how they grow.
    phis: Vector<(u32, u32)>;
    sums: Vector<Total>;
    // Values that become vectors, in any order.
    values: Vector<u32>;
    // Values that are true or false, as masks.
    masks: Vector<u32>;
    // Results that have to fit.
    checked: Vector<u32>;
    // Where to put what stays the same, and what does not.
    before: u32;
    loop: u32;
    // The vectors for each value, its masks, and the same number in every place
    made: Map<(u32, u32), u32>;
    madeMasks: Map<(u32, u32), u32>;
    spreads: Map<u64, u32>;
    // Masks for results that do not fit
    failures: Vector<u32>;
}

// How to get a mask from two vectors: with an instruction, which may want them
// in the other order, and may answer the opposite.
struct Comparison {
    work: LaneWork;
    isSwapped: bool;
    isOpposite: bool;
}

// Whether the lower bytes of a number say what the others are.
enum Filling implements Equal { Unknown, Zeros, Sign, Both }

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
    let work = Vectorizer {
        graph: graph, asm: asm, block: block, counter: index, next: next, size: 0, accesses: Vector.new(), phis: Vector.new(), sums: Vector.new(), values: Vector.new(), masks: Vector.new(), checked: Vector.new(),
        before: 0, loop: 0, made: Map.new(), madeMasks: Map.new(), spreads: Map.new(), failures: Vector.new(),
    };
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
        let (hasStore, readsLate) = (false, false);
        for (const id of &self.graph.blocks[self.block].code) {
            const value = self.graph.values[*id];
            match (value.op) {
                Load | Store => {
                    if (value.isVolatile || self.size != 0 && self.size != value.size || value.size > 8 || !self.isAddress(value.a, value.size, 4)) { return false; }
                    self.size = value.size;
                    hasStore = hasStore || value.op == Do.Store;
                    readsLate = readsLate || hasStore && value.op == Do.Load;
                    self.accesses.push(Access { id: *id, address: value.a, offset: value.number, isStore: value.op == Do.Store });
                },
                Phi => {
                    if (*id == self.counter) { continue; }
                    const way = self.graph.blocks[self.block].from.iterate().findIndex((from) => *from == self.block) ?? return false;
                    self.phis.push((*id, self.graph.lists[value.list][way]));
                },
                AddChecked | SubtractChecked => { self.checked.push(*id); },
                Copy | Clear | MultiplyChecked | Call | CallPointer | Result | TrapIf | TrapIndex | Trap | Atomic | Fence => { return false; },
                _ => {},
            }
        }
        // Writing waits until all results fit.
        return self.size != 0 && (self.checked.isEmpty() || !readsLate);
    }

    // Whether every value that matters can be a vector.
    private function understand(self: &mut Vectorizer): bool {
        for (const access of self.accesses.clone().intoIterator()) {
            const value = self.graph.values[access.id];
            if (access.isStore && !self.isData(value.b)) { return false; }
        }
        for (const (choice, sum) of self.phis.clone().intoIterator()) {
            const total = self.totalOf(choice, sum) ?? return false;
            self.sums.push(total);
        }
        // Totals have a test of their own.
        self.checked = self.checked.iterate().filter((id) => !self.sums.iterate().some((total) => total.sum == **id)).map((id) => *id).collect();
        for (const id of self.checked.clone().intoIterator()) { if (!self.isData(id)) { return false; } }
        const isUseful = !self.sums.isEmpty() || self.accesses.iterate().some((access) => access.isStore);
        return isUseful && self.values.length + self.masks.length <= MOST_VALUES;
    }

    // How a number grows. Floats would give another result in another order.
    private function totalOf(self: &mut Vectorizer, choice: u32, sum: u32): Total | null {
        const (given, value) = (self.graph.values[choice], self.graph.values[sum]);
        if (given.type != value.type || given.type != Type.Long && (given.type != Type.Short || self.size != 4)) { return null; }
        const isWide = given.type == Type.Long && self.size < 8;
        let total = Total { choice, sum, addend: 0, condition: 0, isOpposite: false, step: 0, isWide, isSigned: false, work: LaneWork.Add };
        if (value.op == Do.Choose) {
            if (self.extremeOf(choice, sum) is Some((work, addend))) {
                (total.work, total.addend) = (work, addend);
                return Some(total);
            }
            // `isTrue ? total + 1 : total`
            total.isOpposite = value.b == choice;
            const more = total.isOpposite ? value.b == value.c ? 0 as u32 : value.c : value.b;
            const inner = self.graph.values[more];
            const number = self.graph.values[inner.b];
            const isStep = inner.op == Do.Add && inner.a == choice && number.op == Do.Constant && number.number < 128 && (total.isOpposite || value.c == choice);
            if (!isStep || self.usesInside(choice) != 2 || self.usesInside(more) != 1 || self.usesInside(sum) > 1 || !self.isMask(value.a)) { return null; }
            (total.condition, total.step) = (value.a, number.number);
            return Some(total);
        }
        if (value.op != Do.Add && (value.op != Do.AddChecked || !isWide)) { return null; }
        if ((value.a == choice) == (value.b == choice) || !self.isOnlyUse(choice, sum) || self.usesInside(sum) > 1) { return null; }
        total.addend = value.a == choice ? value.b : value.a;
        if (!isWide) { return self.isData(total.addend) ? Some(total) : null; }
        const addend = self.graph.values[total.addend];
        if (addend.op != Do.Extend || addend.size > 4 || addend.size < self.size) { return null; }
        const inner = self.graph.values[addend.a];
        if (inner.type != Type.Short || !self.isData(addend.a)) { return null; }
        // The bytes that the addition sees say whether there is a sign.
        total.isSigned = addend.isSigned;
        if (addend.size > self.size) {
            const filling = self.fillingOf(addend.a, FAR);
            if (filling == Filling.Unknown || filling == Filling.Sign && !addend.isSigned) { return null; }
            total.isSigned = filling == Filling.Sign;
        }
        total.addend = addend.a;
        // See `fitsAll`.
        if (value.op == Do.AddChecked && total.isSigned && !value.isSigned) { return null; }
        return Some(total);
    }

    // The smallest or largest number so far, and what it is compared with.
    private function extremeOf(self: &mut Vectorizer, choice: u32, sum: u32): (LaneWork, u32) | null {
        const value = self.graph.values[sum];
        const test = self.graph.values[value.a];
        if (value.type != Type.Short || test.op != Do.Compare || self.usesInside(choice) != 2 || self.usesInside(sum) > 1) { return null; }
        const other = value.b == choice ? value.c : value.b;
        const isPair = (a: u32, b: u32): bool => a == choice && b == other || a == other && b == choice;
        if (other == choice || !isPair(value.b, value.c) || !isPair(test.a, test.b) || !self.isData(other)) { return null; }
        // Both are extended in the same way.
        const filling = self.fillingOf(other, FAR);
        const (condition, isSigned) = match (conditionFrom(test.kind)) {
            Less | LessEqual => (Condition.Less, true), Greater | GreaterEqual => (Condition.Greater, true),
            Below | BelowEqual => (Condition.Less, false), Above | AboveEqual => (Condition.Greater, false),
            _ => { return null; },
        };
        if (self.size < 4 && filling != (isSigned ? Filling.Sign : Filling.Zeros)) { return null; }
        // The smaller one is chosen if the first is less, and it is the first.
        const isSmallest = (condition == Condition.Less) == (test.a == value.b);
        const work = isSigned ? (isSmallest ? LaneWork.Minimum : LaneWork.Maximum) : isSmallest ? LaneWork.MinimumUnsigned : LaneWork.MaximumUnsigned;
        return self.asm.hasLanes(work, self.size as usize) ? Some((work, other)) : null;
    }

    // Whether a checked sum of a few numbers with up to four bytes has to fit
    // into eight bytes: it starts far from both ends, and there are not many.
    private function fitsAll(self: &mut Vectorizer, total: &Total, given: u32, room: u32): u32 {
        const before = self.before;
        const most = self.number(before, 1 << 30);
        const isShort = self.compare(before, Condition.Below, room, most);
        const half = self.number(before, 1 << 63);
        const isSigned = self.graph.values[total.sum].isSigned;
        const quarter = self.number(before, 1 << 62);
        const start = isSigned ? self.add(before, Do.Add, given, quarter) : given;
        const isNear = self.compare(before, Condition.Below, start, half);
        return self.graph.append(before, Value { ...NOTHING, op: Do.And, type: Type.Short, a: isShort, b: isNear });
    }

    // What a round adds to a total, as a vector.
    private function addendOf(self: &mut Vectorizer, total: &Total, part: u32): u32 {
        let out: u32 = 0;
        if (total.condition == 0) { out = self.vectorOf(total.addend, part); } else {
            let mask = self.maskOf(total.condition, part);
            if (total.isOpposite) {
                const all = self.spread(ALL);
                mask = self.lanes(LaneWork.Xor, mask, all);
            }
            const step = self.spread(total.step);
            out = self.lanes(LaneWork.And, mask, step);
        }
        if (!total.isWide) { return out; }
        const isShifted = total.isSigned && !self.asm.canSumPairs(self.size as usize, true);
        if (isShifted) {
            // Without a sign, every number is this much larger.
            const sign = self.spread(1 as u64 << (self.size as u64 * 8 - 1));
            out = self.lanes(LaneWork.Xor, out, sign);
        }
        out = self.graph.append(self.loop, Value { ...NOTHING, op: Do.SumPairs, type: Type.Vector, kind: 8, size: self.size, isSigned: total.isSigned && !isShifted, a: out });
        if (isShifted) {
            const extra = self.graph.append(self.before, Value { ...NOTHING, op: Do.Constant, type: Type.Long, number: (0 as u64).wrappingSub(8 / self.size as u64 << (self.size as u64 * 8 - 1)) });
            const all = self.graph.append(self.before, Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: 8, a: extra });
            out = self.addTotals(total, self.loop, out, all);
        }
        return out;
    }

    private function addTotals(self: &mut Vectorizer, total: &Total, block: u32, a: u32, b: u32): u32 {
        return self.graph.append(block, Value { ...NOTHING, op: Do.Lanes, type: Type.Vector, kind: total.work as u8, size: total.isWide ? 8 : self.size, a: a, b: b });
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
        const isWide = value.type == Type.Double || value.type == Type.Long;
        if (value.type == Type.Vector || isWide != (self.size == 8)) { return false; }
        if (self.isSame(id)) { return true; }
        if (value.op == Do.Load) { self.values.push(id); return true; }
        // Shorter numbers are extended for the processor.
        if (value.op == Do.Extend && value.type == Type.Short && value.size >= self.size) { return self.isData(value.a); }
        if (!self.isMask(id) && !self.canCompute(value)) { return false; }
        self.values.push(id);
        return true;
    }

    private function canCompute(self: &mut Vectorizer, value: Value): bool {
        if (self.workOf(value) != null) { return self.isData(value.a) && self.isData(value.b); }
        return match (value.op) {
            Choose => self.isMask(value.a) && self.isData(value.b) && self.isData(value.c),
            ShiftLeft if (self.isMask(value.a)) => self.graph.values[value.b].op == Do.Constant && self.graph.values[value.b].number < self.size as u64 * 8,
            ShiftLeft | ShiftRight | ShiftRightUnsigned => self.canShift(value) && self.isData(value.a),
            AddChecked | SubtractChecked => value.size == self.size && self.isData(value.a) && self.isData(value.b)
                && (value.isSigned ? self.canCompare(LaneWork.Less) : self.canCompare(LaneWork.LessUnsigned)),
            _ => false,
        };
    }

    // Shifts to the right need the upper bytes, so those have to follow from the
    // lower ones.
    private function canShift(self: &Vectorizer, value: Value): bool {
        const count = self.graph.values[value.b];
        if (count.op != Do.Constant || count.number >= self.size as u64 * 8) { return false; }
        if (value.op == Do.ShiftLeft) { return self.asm.canShiftLanes(self.size as usize, false); }
        const filling = self.fillingOf(value.a, FAR);
        const isSigned = filling == Filling.Both ? value.op == Do.ShiftRight : filling == Filling.Sign;
        if (filling == Filling.Unknown || isSigned && value.op == Do.ShiftRightUnsigned) { return false; }
        return self.asm.canShiftLanes(self.size as usize, isSigned);
    }

    private function fillingOf(self: &Vectorizer, id: u32, depth: u32): Filling {
        if (self.size >= 4) { return Filling.Both; }
        const value = self.graph.values[id];
        const bits = self.size as u64 * 8;
        return match (value.op) {
            Load | Extend | AddChecked | SubtractChecked if (value.size == self.size) => value.isSigned ? Filling.Sign : Filling.Zeros,
            Load | Extend if (value.size < self.size && !value.isSigned) => Filling.Both,
            Constant => {
                const number = value.number & 0xFFFFFFFF;
                const half = 1 as u64 << (bits - 1);
                return number < half ? Filling.Both : number < half * 2 ? Filling.Zeros : number >= 0x100000000 - half ? Filling.Sign : Filling.Unknown;
            },
            Compare | CompareFloats => Filling.Both,
            And | Or | Xor | Choose if (depth > 0) => {
                const left = self.fillingOf(value.op == Do.Choose ? value.c : value.a, depth - 1);
                const right = self.fillingOf(value.b, depth - 1);
                return left == Filling.Both ? right : right == Filling.Both || left == right ? left : Filling.Unknown;
            },
            _ => Filling.Unknown,
        };
    }

    private function canCompare(self: &Vectorizer, work: LaneWork): bool {
        // Signed numbers have the same order when their signs change.
        return self.asm.hasLanes(work, self.size as usize) || work == LaneWork.LessUnsigned && self.asm.hasLanes(LaneWork.Less, self.size as usize);
    }

    private function comparisonOf(self: &Vectorizer, value: Value): Comparison | null {
        const condition = conditionFrom(value.kind);
        if (value.op == Do.CompareFloats) {
            if (value.size != self.size) { return null; }
            return match (condition) {
                Equal => Comparison { work: LaneWork.FloatEqual, isSwapped: false, isOpposite: false },
                NotEqual => Comparison { work: LaneWork.FloatEqual, isSwapped: false, isOpposite: true },
                Less => Comparison { work: LaneWork.FloatLess, isSwapped: false, isOpposite: false },
                LessEqual => Comparison { work: LaneWork.FloatAtMost, isSwapped: false, isOpposite: false },
                Greater => Comparison { work: LaneWork.FloatLess, isSwapped: true, isOpposite: false },
                GreaterEqual => Comparison { work: LaneWork.FloatAtMost, isSwapped: true, isOpposite: false },
                _ => null,
            };
        }
        if (value.size != self.size.max(4)) { return null; }
        const (left, right) = (self.fillingOf(value.a, FAR), self.fillingOf(value.b, FAR));
        const filling = left == Filling.Both ? right : right == Filling.Both || left == right ? left : Filling.Unknown;
        if (filling == Filling.Unknown) { return null; }
        // Numbers without a sign have the same order either way.
        const signed = filling == Filling.Zeros ? LaneWork.LessUnsigned : LaneWork.Less;
        const found = match (condition) {
            Equal => Comparison { work: LaneWork.Equal, isSwapped: false, isOpposite: false },
            NotEqual => Comparison { work: LaneWork.Equal, isSwapped: false, isOpposite: true },
            Less => Comparison { work: signed, isSwapped: false, isOpposite: false },
            GreaterEqual => Comparison { work: signed, isSwapped: false, isOpposite: true },
            Greater => Comparison { work: signed, isSwapped: true, isOpposite: false },
            LessEqual => Comparison { work: signed, isSwapped: true, isOpposite: true },
            Below => Comparison { work: LaneWork.LessUnsigned, isSwapped: false, isOpposite: false },
            AboveEqual => Comparison { work: LaneWork.LessUnsigned, isSwapped: false, isOpposite: true },
            Above => Comparison { work: LaneWork.LessUnsigned, isSwapped: true, isOpposite: false },
            BelowEqual => Comparison { work: LaneWork.LessUnsigned, isSwapped: true, isOpposite: true },
            _ => { return null; },
        };
        return self.canCompare(found.work) ? found : null;
    }

    // Whether a value is the answer to a question about the numbers of a place.
    private function isMask(self: &mut Vectorizer, id: u32): bool {
        if (self.masks.contains(&id)) { return true; }
        const value = self.graph.values[id];
        if (self.isSame(id)) { return false; }
        const isKnown = match (value.op) {
            Compare | CompareFloats => self.comparisonOf(value) != null && self.isData(value.a) && self.isData(value.b),
            And | Or => self.isMask(value.a) && self.isMask(value.b),
            Xor => self.isOne(value.b) && self.isMask(value.a),
            Extend | Narrow => { return self.isMask(value.a); },
            _ => false,
        };
        if (isKnown) { self.masks.push(id); }
        return isKnown;
    }

    private function isOne(self: &Vectorizer, id: u32): bool { return self.graph.values[id].op == Do.Constant && self.graph.values[id].number == 1; }

    // Write the new loop

    private function write(self: &mut Vectorizer, end: u32): bool {
        const block = self.block;
        const before = entrance(self.graph, block, (other) => other == block);
        self.before = before;
        const entry = self.graph.blocks[block].from.iterate().findIndex((from) => *from == before) ?? return false;
        const first = self.graph.lists[self.graph.values[self.counter].list][entry];
        const parts = self.values.length + self.masks.length <= SMALL ? PARTS : 1;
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
        for (const total of self.sums.clone().iterate()) {
            if (self.graph.values[total.sum].op != Do.AddChecked) { continue; }
            const given = self.graph.lists[self.graph.values[total.choice].list][entry];
            tests.push(self.fitsAll(total, given, room));
        }
        let all = self.compare(before, Condition.Below, first, end);
        for (const test of &tests) { all = self.graph.append(before, Value { ...NOTHING, op: Do.And, type: Type.Short, a: all, b: *test }); }
        // At least one round is left for the original.
        const limit = self.add(before, Do.Subtract, end, counts);

        const loop = self.graph.addBlock();
        self.loop = loop;
        const index = self.graph.append(loop, Value { ...NOTHING, op: Do.Phi, type: Type.Long });
        let indices = Map<u32, u32>.new();
        indices.set(self.counter, index);
        for (const total of self.sums.clone().iterate()) {
            const choice = total.choice;
            // The first number does not change which one is the largest.
            const given = self.graph.lists[self.graph.values[choice].list][entry];
            const isSum = total.work == LaneWork.Add;
            const empty = isSum ? self.spread(0) : self.graph.append(before, Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: self.size, a: given });
            for (const part of 0..parts) {
                const list = self.graph.addList([empty, 0].toVector());
                const total = self.graph.append(loop, Value { ...NOTHING, op: Do.Phi, type: Type.Vector, list: list });
                self.made.set((choice, part), total);
            }
        }
        // Without results that have to fit, everything keeps its order.
        const code = self.graph.blocks[block].code.clone();
        let last = loop;
        let stopped: u32 = 0;
        if (!self.checked.isEmpty()) {
            for (const id of &code) { if (self.graph.values[*id].op == Do.Load) { self.move(*id, parts, loop, &mut indices); } }
            for (const id of self.checked.clone().intoIterator()) { for (const part of 0..parts) { self.vectorOf(id, part); } }
            let all: u32 = 0;
            for (const failure of self.failures.clone().intoIterator()) { all = all == 0 ? failure : self.lanes(LaneWork.Or, all, failure); }
            const any = self.graph.append(loop, Value { ...NOTHING, op: Do.AnyLane, type: Type.Short, a: all });
            last = self.graph.addBlock();
            stopped = self.graph.addBlock();
            self.graph.branch(loop, any, stopped, last);
            self.graph.blocks[last].from.push(loop);
            self.graph.blocks[stopped].from.push(loop);
            self.loop = last;
        }
        for (const id of &code) {
            const op = self.graph.values[*id].op;
            if (op == Do.Store || op == Do.Load && self.checked.isEmpty()) { self.move(*id, parts, last, &mut indices); }
            const total = self.sums.iterate().find((item) => item.sum == *id).map((item) => item.clone()) ?? continue;
            for (const part of 0..parts) {
                const (old, more) = (*self.made.get(&(total.choice, part))!, self.addendOf(&total, part));
                const sum = self.addTotals(&total, self.loop, old, more);
                self.made.set((*id, part), sum);
            }
        }
        const step = self.number(last, count);
        const next = self.graph.append(last, Value { ...NOTHING, op: Do.Add, kind: EXACT, type: Type.Long, a: index, b: step });
        const indexList = self.graph.addList([first, next].toVector());
        self.graph.values[index].list = indexList;
        const goesOn = self.compare(last, Condition.Below, next, limit);
        const after = self.graph.addBlock();
        self.graph.branch(last, goesOn, loop, after);
        self.graph.blocks[after].from.push(last);
        self.graph.blocks[loop].from = [before, last].toVector();
        for (const total of self.sums.clone().iterate()) {
            const (choice, sum) = (total.choice, total.sum);
            for (const part of 0..parts) {
                const list = self.graph.values[*self.made.get(&(choice, part))!].list;
                self.graph.lists[list][1] = *self.made.get(&(sum, part))!;
            }
        }
        self.leave(after, next, true, parts, entry);
        if (stopped != 0) { self.leave(stopped, index, false, parts, entry); }
        self.graph.branch(before, all, loop, block);
        return true;
    }

    // Add up the parts, and let the original go on with them.
    private function leave(self: &mut Vectorizer, from: u32, index: u32, isDone: bool, parts: u32, entry: usize): void {
        let totals = Vector.of([(self.counter, index)]);
        for (const item of self.sums.clone().iterate()) {
            const choice = item.choice;
            let total: u32 = 0;
            for (const part of 0..parts) {
                const last = *self.made.get(&(isDone ? item.sum : choice, part))!;
                total = total == 0 ? last : self.addTotals(item, from, total, last);
            }
            let bits: u64 = item.work != LaneWork.Add && self.asm.needsHalves() ? 32 : 0;
            while (bits >= self.size as u64 * 8) {
                const count = self.graph.append(from, Value { ...NOTHING, op: Do.Constant, type: Type.Short, number: bits });
                const shifted = self.graph.append(from, Value { ...NOTHING, op: Do.ShiftLanes, type: Type.Vector, kind: 1, size: 8, a: total, b: count });
                total = self.addTotals(item, from, total, shifted);
                bits /= 2;
            }
            const type = self.graph.values[choice].type;
            const added = self.graph.append(from, Value { ...NOTHING, op: Do.SumLanes, type: type, kind: item.work as u8, size: item.isWide ? 8 : self.size, a: total });
            if (item.work != LaneWork.Add) { totals.push((choice, added)); continue; }
            const given = self.graph.lists[self.graph.values[choice].list][entry];
            totals.push((choice, self.graph.append(from, Value { ...NOTHING, op: Do.Add, type: type, a: added, b: given })));
        }
        self.graph.jump(from, self.block);
        self.graph.blocks[self.block].from.push(from);
        for (const (choice, value) of &totals) { const list = self.graph.values[*choice].list; self.graph.lists[list].push(*value); }
    }

    // Read or write vectors instead of numbers.
    private function move(self: &mut Vectorizer, id: u32, parts: u32, to: u32, indices: &mut Map<u32, u32>): void {
        const value = self.graph.values[id];
        const isStore = value.op == Do.Store;
        for (const part of 0..parts) {
            const address = self.copyIndex(value.a, to, indices);
            const data = isStore ? self.vectorOf(value.b, part) : 0;
            const own = self.graph.append(to, Value {
                ...NOTHING, op: value.op, type: isStore ? Type.None : Type.Vector, size: 16, a: address, b: data, number: value.number + 16 * part as u64, node: value.node,
            });
            self.made.set((id, part), own);
        }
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

    private function lanes(self: &mut Vectorizer, work: LaneWork, a: u32, b: u32): u32 {
        if (!self.asm.hasLanes(work, self.size as usize) && work == LaneWork.LessUnsigned) {
            const sign = self.spread(1 as u64 << (self.size as u64 * 8 - 1));
            const (left, right) = (self.lanes(LaneWork.Xor, a, sign), self.lanes(LaneWork.Xor, b, sign));
            return self.lanes(LaneWork.Less, left, right);
        }
        return self.graph.append(self.loop, Value { ...NOTHING, op: Do.Lanes, type: Type.Vector, kind: work as u8, size: self.size, a: a, b: b });
    }

    // The same number in every place.
    private function spread(self: &mut Vectorizer, number: u64): u32 {
        if (self.spreads.get(&number) is Some(found)) { return *found; }
        const one = self.graph.append(self.before, Value { ...NOTHING, op: Do.Constant, type: self.size == 8 ? Type.Long : Type.Short, number: number });
        const own = self.graph.append(self.before, Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: self.size, a: one });
        self.spreads.set(number, own);
        return own;
    }

    private function vectorOf(self: &mut Vectorizer, id: u32, part: u32): u32 {
        // What stays the same is equal in all parts.
        const own = self.isSame(id) ? 0 as u32 : part;
        if (self.made.get(&(id, own)) is Some(found)) { return *found; }
        const value = self.graph.values[id];
        let out: u32 = 0;
        if (self.isSame(id)) {
            out = self.graph.append(self.before, Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: self.size, a: id });
        } else if (self.masks.contains(&id) || value.op == Do.Extend && self.isMask(value.a)) {
            const (mask, one) = (self.maskOf(id, part), self.spread(1));
            out = self.lanes(LaneWork.And, mask, one);
        } else if (value.op == Do.Extend) {
            out = self.vectorOf(value.a, part);
        } else if (value.op == Do.Choose) {
            out = self.chosen(value, part);
        } else if (value.op == Do.ShiftLeft && self.masks.contains(&value.a)) {
            const (mask, bit) = (self.maskOf(value.a, part), self.spread(1 as u64 << self.graph.values[value.b].number));
            out = self.lanes(LaneWork.And, mask, bit);
        } else if (value.op == Do.ShiftLeft || value.op == Do.ShiftRight || value.op == Do.ShiftRightUnsigned) {
            const filling = self.fillingOf(value.a, FAR);
            const isSigned = value.op == Do.ShiftRight && (filling == Filling.Both || filling == Filling.Sign);
            const from = self.vectorOf(value.a, part);
            const count = self.graph.append(self.before, Value { ...NOTHING, op: Do.Constant, type: Type.Short, number: self.graph.values[value.b].number });
            const kind: u8 = value.op == Do.ShiftLeft ? 0 : 1;
            out = self.graph.append(self.loop, Value { ...NOTHING, op: Do.ShiftLanes, type: Type.Vector, kind: kind, size: self.size, isSigned: isSigned, a: from, b: count });
        } else if (value.op == Do.AddChecked || value.op == Do.SubtractChecked) {
            out = self.checkedOf(value, part);
        } else {
            const (left, right) = (self.vectorOf(value.a, part), self.vectorOf(value.b, part));
            out = self.lanes(self.workOf(value)!, left, right);
        }
        self.made.set((id, own), out);
        return out;
    }

    private function chosen(self: &mut Vectorizer, value: Value, part: u32): u32 {
        const test = self.graph.values[value.a];
        const how = test.op == Do.Compare || test.op == Do.CompareFloats ? self.comparisonOf(test) : null;
        // Nobody has to turn a mask around when both sides can change places.
        const isOpposite = how.isSome() && how!.isOpposite;
        const (yes, no) = isOpposite ? (value.c, value.b) : (value.b, value.c);
        if (how.isSome()) {
            const (small, large) = how!.isSwapped ? (test.b, test.a) : (test.a, test.b);
            const isUnsigned = how!.work == LaneWork.LessUnsigned;
            const least = isUnsigned ? LaneWork.MinimumUnsigned : LaneWork.Minimum;
            const most = isUnsigned ? LaneWork.MaximumUnsigned : LaneWork.Maximum;
            if (isUnsigned || how!.work == LaneWork.Less) {
                const work = small == yes && large == no ? least : most;
                if ((small == yes && large == no || small == no && large == yes) && self.asm.hasLanes(work, self.size as usize)) {
                    const (left, right) = (self.vectorOf(yes, part), self.vectorOf(no, part));
                    return self.lanes(work, left, right);
                }
            }
        }
        const mask = isOpposite ? self.compared(test, how!, part) : self.maskOf(value.a, part);
        const first = self.vectorOf(yes, part);
        if (self.isZero(no)) { return self.lanes(LaneWork.And, first, mask); }
        const second = self.vectorOf(no, part);
        return self.graph.append(self.loop, Value { ...NOTHING, op: Do.Choose, type: Type.Vector, a: mask, b: first, c: second });
    }

    private function compared(self: &mut Vectorizer, value: Value, how: Comparison, part: u32): u32 {
        const (left, right) = (self.vectorOf(value.a, part), self.vectorOf(value.b, part));
        return self.lanes(how.work, how.isSwapped ? right : left, how.isSwapped ? left : right);
    }

    private function isZero(self: &Vectorizer, id: u32): bool { return self.graph.values[id].op == Do.Constant && self.graph.values[id].number == 0; }

    // A sum or a difference, and a mask for those that do not fit.
    private function checkedOf(self: &mut Vectorizer, value: Value, part: u32): u32 {
        const isSum = value.op == Do.AddChecked;
        const (left, right) = (self.vectorOf(value.a, part), self.vectorOf(value.b, part));
        const out = self.lanes(isSum ? LaneWork.Add : LaneWork.Subtract, left, right);
        let failure: u32 = 0;
        if (value.isSigned) {
            // The sign is wrong if it differs from both numbers of a sum, or from
            // the first of two numbers with different signs.
            const first = self.lanes(LaneWork.Xor, left, out);
            const second = self.lanes(LaneWork.Xor, isSum ? right : left, isSum ? out : right);
            const both = self.lanes(LaneWork.And, first, second);
            const zero = self.spread(0);
            failure = self.lanes(LaneWork.Less, both, zero);
        } else {
            failure = self.lanes(LaneWork.LessUnsigned, isSum ? out : left, isSum ? left : right);
        }
        self.failures.push(failure);
        return out;
    }

    private function maskOf(self: &mut Vectorizer, id: u32, part: u32): u32 {
        if (self.madeMasks.get(&(id, part)) is Some(found)) { return *found; }
        const value = self.graph.values[id];
        let out: u32 = 0;
        if (value.op == Do.Extend || value.op == Do.Narrow) {
            out = self.maskOf(value.a, part);
        } else if (value.op == Do.And || value.op == Do.Or) {
            const (left, right) = (self.maskOf(value.a, part), self.maskOf(value.b, part));
            out = self.lanes(value.op == Do.And ? LaneWork.And : LaneWork.Or, left, right);
        } else if (value.op == Do.Xor) {
            const (mask, all) = (self.maskOf(value.a, part), self.spread(ALL));
            out = self.lanes(LaneWork.Xor, mask, all);
        } else {
            const how = self.comparisonOf(value)!;
            out = self.compared(value, how, part);
            if (how.isOpposite) {
                const all = self.spread(ALL);
                out = self.lanes(LaneWork.Xor, out, all);
            }
        }
        self.madeMasks.set((id, part), out);
        return out;
    }
}
