// Decides which register holds each value.
//
// Values that a choice connects form a group and share a register if they
// never live at the same time. Groups get registers in the order of how much
// that saves. A group can lose its register to a more important one. Then it
// moves to memory, and only the pieces of code that use it load it again.
import { Do, End, FLOATS, Graph, isCall, isFixed, ON_STACK, Type, Value } from "./graph.dm";
import { APART } from "./early.dm";
import { Bank, BitCount, Machine, Work } from "./machine.dm";
import { Plan } from "./prepare.dm";
import { Heap } from "std/heap";

// Every instruction has four moments: it reads, it changes registers on the
// way, it writes its result, and the last one is for loads before the next
// instruction.
export const READ: u32 = 0;
const DURING: u32 = 1;
export const WRITE: u32 = 2;
const SPAN: u32 = 4;

const NONE: u32 = 0xFFFFFFFF;
// Nobody can take the register from these.
const ALWAYS: f32 = 1.0e30;
// The last level of an interval.
const SINGLE: u32 = 3;
// Instructions between two uses that still share a register.
const NEAR: u32 = 16;

// Where a range starts, and the first moment after it.
struct Range {
    start: u32;
    end: u32;
}

// An instruction that uses a group of values.
struct Touch {
    at: u32;
    isWrite: bool;
    // The instruction can also use memory.
    isAnywhere: bool;
    cost: f32;
    block: u32;
}

// A time during which a group wants one register.
struct Interval {
    group: u32;
    ranges: Vector<Range>;
    weight: f32;
    cost: f32;
    register: u32;
    // 0 is for a whole group, 1 for its part of a block, 2 for uses next to
    // each other, and 3 for one instruction.
    level: u32;
    isLoaded: bool;
}

struct Wish {
    weight: f32;
    interval: u32;
}

extend Wish implements Ordered {
    function compare(self: &Wish, other: &Wish): i32 { return self.weight.compare(&other.weight); }
}

struct Taken {
    range: Range;
    interval: u32;
}

// Registers that an instruction changes.
struct Change {
    range: Range;
    registers: u64;
}

export struct Homes {
    // The number of each instruction, and of the start and the end of blocks.
    numbers: Vector<u32>;
    starts: Vector<u32>;
    ends: Vector<u32>;
    // The group of each value.
    groups: Vector<u32>;
    private intervals: Vector<Interval>;
    // The intervals of each group.
    private pieces: Vector<Vector<u32>>;
    // Where each group is in memory, as a number of a word.
    private words: Vector<u32>;
    wordCount: usize;
    // Registers to load before an instruction: its number, the group, and the
    // register.
    loads: Vector<(u32, u32, u32)>;
    used: u64;
    hasFailed: bool;

    // The register of a value at a moment.
    function registerAt(self: &Homes, value: u32, moment: u32): u32 | null {
        for (const id of &self.pieces[self.groups[value]]) {
            const interval = &self.intervals[*id];
            if (interval.register == NONE) { continue; }
            if (interval.level == 0) { return Some(interval.register); }
            if (interval.ranges[0].start <= moment && moment < interval.ranges[0].end) { return Some(interval.register); }
        }
        return null;
    }

    function wordOf(self: &Homes, value: u32): u32 | null {
        const word = self.words[self.groups[value]];
        return word == NONE ? null : Some(word);
    }

    // Whether a constant leaves its register as soon as it is there. Those that
    // use it compute it again.
    function isForgotten(self: &Homes, value: u32): bool {
        const moment = self.numbers[value] * SPAN + WRITE;
        return self.pieces[self.groups[value]].iterate().every((id) => {
            const interval = &self.intervals[*id];
            const range = interval.ranges[0];
            return interval.level != 0 && (moment < range.start || range.end <= moment || range.end == moment + 1);
        });
    }

    // Whether a value only lives in some registers.
    function staysIn(self: &Homes, value: u32, registers: u64): bool {
        const group = self.groups[value];
        return self.words[group] == NONE && self.pieces[group].iterate().every((id) => {
            const register = self.intervals[*id].register;
            return register == NONE || (registers >> register as u64 & 1) == 1;
        });
    }
}

// The operands of an instruction, divided into those that need a register and
// those that can be anywhere. Folded values stand for their own operands.
export function operandsOf(graph: &Graph, isFolded: &Vector<bool>, id: u32, registers: &mut Vector<u32>, others: &mut Vector<u32>): void {
    const value = graph.values[id];
    if (isFixed(value.op)) { return; }
    if (value.op == Do.Phi || value.op == Do.Parameter || value.op == Do.Result) { return; }
    if (isCall(value.op)) {
        addOther(graph, isFolded, value.a, others);
        const list = &graph.lists[value.list];
        for (let n: usize = 1; n < list.length; n += 2) { addOther(graph, isFolded, list[n], others); }
        return;
    }
    addOperand(graph, isFolded, value.a, registers, others);
    addOperand(graph, isFolded, value.b, registers, others);
    if (value.op == Do.Choose || value.op == Do.Atomic) { addOperand(graph, isFolded, value.c, registers, others); } else { addOther(graph, isFolded, value.c, others); }
}

function addOther(graph: &Graph, isFolded: &Vector<bool>, id: u32, others: &mut Vector<u32>): void {
    if (id != 0 && !(isFolded[id] && isFixed(graph.values[id].op))) { others.push(id); }
}

function addOperand(graph: &Graph, isFolded: &Vector<bool>, id: u32, registers: &mut Vector<u32>, others: &mut Vector<u32>): void {
    if (id == 0) { return; }
    if (isFolded[id]) { operandsOf(graph, isFolded, id, registers, others); } else { registers.push(id); }
}

export function isFloat(type: Type): bool { return type == Type.Single || type == Type.Double || type == Type.Vector; }

// Work that needs certain registers.
export function workOf(graph: &Graph, isFolded: &Vector<bool>, value: Value): Work {
    return match (value.op) {
        ShiftLeft | ShiftRight | ShiftRightUnsigned if (!isFolded[value.b]) => Work.Shift,
        Divide | Remainder => Work.Divide,
        MultiplyHigh => Work.MultiplyUpper,
        MultiplyChecked if (value.size == 8 && !value.isSigned) => Work.MultiplyCheckedLong,
        CountBits if (value.kind == BitCount.Ones as u8) => Work.CountOnes,
        Copy if (value.number > 256) => Work.LargeCopy,
        Clear if (value.number > 256) => Work.LargeClear,
        Atomic => Work.Atomic,
        FromInteger if (value.size == 8 && !value.isSigned) => Work.UnsignedToFloat,
        _ => Work.None,
    };
}

struct Assigner {
    graph: &Graph;
    plan: &Plan;
    asm: &dyn Machine;
    bank: Bank;
    homes: Homes;
    ranges: Vector<Vector<Range>>;
    touches: Vector<Vector<Touch>>;
    // Registers that would save a move, and groups with the same wish.
    hints: Vector<Vector<(u32, f32)>>;
    friends: Vector<Vector<(u32, f32)>>;
    changes: Vector<Change>;
    // Numbers of calls
    calls: Vector<u32>;
    taken: Vector<Vector<Taken>>;
    queue: Heap<Wish>;
    costs: Vector<f32>;
}

export function assignRegisters(graph: &Graph, plan: &Plan, asm: &dyn Machine): Homes {
    const count = graph.values.length;
    let work = Assigner {
        graph: graph, plan: plan, asm: asm, bank: asm.bank(),
        homes: Homes {
            numbers: Vector.filled(NONE, count), starts: Vector.filled(0 as u32, graph.blocks.length), ends: Vector.filled(0 as u32, graph.blocks.length),
            groups: Vector.new(), intervals: Vector.new(), pieces: Vector.new(), words: Vector.filled(NONE, count), wordCount: 0, loads: Vector.new(), used: 0,
            hasFailed: false,
        },
        ranges: Vector.new(), touches: Vector.new(), hints: Vector.new(), friends: Vector.new(), changes: Vector.new(), calls: Vector.new(),
        taken: Vector.new(), queue: Heap<Wish>.new(), costs: Vector.new(),
    };
    for (const id of 0..count as u32) {
        work.homes.groups.push(id);
        work.homes.pieces.push(Vector.new());
        work.ranges.push(Vector.new());
        work.touches.push(Vector.new());
        work.hints.push(Vector.new());
        work.friends.push(Vector.new());
    }
    for (const _ of 0..64) { work.taken.push(Vector.new()); }
    work.number();
    work.findRanges();
    work.join();
    work.assign();
    work.finish();
    return work.homes;
}

extend Assigner {
    private function number(self: &mut Assigner): void {
        for (const _ of 0..self.graph.blocks.length) { self.costs.push(1.0); }
        let next: u32 = 0;
        for (const block of &self.plan.order) {
            let cost: f32 = 1.0;
            for (const _ of 0..self.plan.depths[*block].min(6)) { cost *= 10.0; }
            if (self.graph.blocks[*block].end == End.Stop) { cost = 0.01; }
            self.costs[*block] = cost;
            self.homes.starts[*block] = next;
            next += 1;
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if (value.op == Do.Nothing || self.plan.isFolded[*id]) { continue; }
                match (value.op) {
                    Phi | Parameter => { self.homes.numbers[*id] = self.homes.starts[*block]; },
                    Result => { self.homes.numbers[*id] = self.homes.numbers[value.a]; },
                    _ => {
                        self.homes.numbers[*id] = next;
                        next += 1;
                    },
                }
            }
            self.homes.ends[*block] = next;
            next += 1;
        }
    }

    // Live ranges

    // Values that are needed at the start of each block.
    private function needs(self: &Assigner): Vector<Vector<u64>> {
        const words = (self.graph.values.length + 63) / 64;
        let out = Vector<Vector<u64>>.new();
        let written = Vector<Vector<u64>>.new();
        for (const _ of 0..self.graph.blocks.length) { out.push(Vector.new()); written.push(Vector.new()); }
        let (registers, others) = (Vector<u32>.new(), Vector<u32>.new());
        for (const block of &self.plan.order) {
            let (used, set) = (Vector.filled(0 as u64, words), Vector.filled(0 as u64, words));
            for (const id of &self.graph.blocks[*block].code) {
                if (self.homes.numbers[*id] == NONE) { continue; }
                registers.clear();
                others.clear();
                operandsOf(self.graph, &self.plan.isFolded, *id, &mut registers, &mut others);
                registers.append(&others);
                for (const other of &registers) { if (!hasBit(&set, *other)) { setBit(&mut used, *other); } }
                setBit(&mut set, *id);
            }
            registers.clear();
            others.clear();
            self.endOperands(*block, &mut registers, &mut others);
            registers.append(&others);
            for (const other of &registers) { if (!hasBit(&set, *other)) { setBit(&mut used, *other); } }
            out[*block] = used;
            written[*block] = set;
        }
        let isChanged = true;
        while (isChanged) {
            isChanged = false;
            for (let n = self.plan.order.length; n > 0; n -= 1) {
                const id = self.plan.order[n - 1];
                for (const next of self.ways(id)) {
                    if (*next == NONE) { continue; }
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

    private function ways(self: &Assigner, id: u32): [u32; 2] {
        const block = &self.graph.blocks[id];
        return match (block.end) { Jump => [block.yes, NONE], Branch => [block.yes, block.no], _ => [NONE, NONE] };
    }

    // What the end of a block uses, with the choices of the next one.
    private function endOperands(self: &Assigner, id: u32, registers: &mut Vector<u32>, others: &mut Vector<u32>): void {
        const block = &self.graph.blocks[id];
        match (block.end) {
            Branch => { addOperand(self.graph, &self.plan.isFolded, block.test, registers, others); },
            Return => {
                const list = &self.graph.lists[block.list];
                for (let n: usize = 1; n < list.length; n += 2) { addOther(self.graph, &self.plan.isFolded, list[n], others); }
            },
            Jump => {
                const next = &self.graph.blocks[block.yes];
                const at = next.from.iterate().findIndex((from) => *from == id) ?? return;
                for (const own of &next.code) {
                    const value = self.graph.values[*own];
                    if (value.op == Do.Phi) { addOther(self.graph, &self.plan.isFolded, self.graph.lists[value.list][at], others); }
                }
            },
            _ => {},
        }
    }

    // Blocks are visited from the last to the first, so new ranges go to the
    // end of the list and become part of the last one if they touch it.
    private function addRange(self: &mut Assigner, id: u32, start: u32, end: u32): void {
        const ranges = &mut self.ranges[id];
        if (ranges.length > 0) {
            const last = &mut ranges[ranges.length - 1];
            if (last.start <= end) {
                last.start = last.start.min(start);
                last.end = last.end.max(end);
                return;
            }
        }
        ranges.push(Range { start: start, end: end });
    }

    private function write(self: &mut Assigner, id: u32, moment: u32): void {
        const ranges = &mut self.ranges[id];
        if (ranges.length > 0 && ranges[ranges.length - 1].start <= moment && moment < ranges[ranges.length - 1].end) {
            ranges[ranges.length - 1].start = moment;
        } else {
            // Nobody reads it.
            ranges.push(Range { start: moment, end: moment + 1 });
        }
    }

    private function findRanges(self: &mut Assigner): void {
        const needs = self.needs();
        let (registers, others) = (Vector<u32>.new(), Vector<u32>.new());
        const order = self.plan.order.clone();
        for (let n = order.length; n > 0; n -= 1) {
            const block = order[n - 1];
            const (start, end) = (self.homes.starts[block] * SPAN, self.homes.ends[block] * SPAN);
            const cost = self.costs[block];
            for (const next of self.ways(block)) {
                if (*next == NONE) { continue; }
                for (const word of 0..needs[*next].length) {
                    let bits = needs[*next][word];
                    while (bits != 0) {
                        const id = word as u32 * 64 + bits.trailingZeros() as u32;
                        bits = bits & (bits - 1);
                        self.addRange(id, start, end + SPAN);
                    }
                }
            }
            registers.clear();
            others.clear();
            self.endOperands(block, &mut registers, &mut others);
            for (const id of &registers) { self.touch(*id, self.homes.ends[block], false, false, cost, block); }
            for (const id of &others) { self.touch(*id, self.homes.ends[block], false, true, cost, block); }
            for (const id of &registers) { self.addRange(*id, start, end + DURING); }
            for (const id of &others) { self.addRange(*id, start, end + DURING); }
            for (let k = self.graph.blocks[block].code.length; k > 0; k -= 1) {
                const id = self.graph.blocks[block].code[k - 1];
                const number = self.homes.numbers[id];
                if (number == NONE) { continue; }
                const value = self.graph.values[id];
                if (value.type != Type.None) {
                    const isMoved = value.op == Do.Phi || value.op == Do.Parameter || value.op == Do.Result;
                    self.write(id, number * SPAN + WRITE);
                    self.touch(id, number, true, isMoved, cost, block);
                }
                registers.clear();
                others.clear();
                operandsOf(self.graph, &self.plan.isFolded, id, &mut registers, &mut others);
                // A failure reads the place of the caller, which may stay in memory.
                const otherCost: f32 = isCall(value.op) ? cost : 0.0;
                for (const other of &registers) { self.addRange(*other, start, number * SPAN + DURING); self.touch(*other, number, false, false, cost, block); }
                for (const other of &others) { self.addRange(*other, start, number * SPAN + DURING); self.touch(*other, number, false, true, otherCost, block); }
                self.change(value, number);
                self.hint(id, value, cost);
            }
            const list = self.graph.blocks[block].list;
            if (self.graph.blocks[block].end == End.Return) {
                for (let n: usize = 0; n < self.graph.lists[list].length; n += 2) { self.hintAt(self.graph.lists[list][n + 1], self.graph.lists[list][n], cost); }
            }
        }
        for (const ranges of self.ranges.iterateMut()) { ranges.asMutSlice().reverse(); }
        self.changes.asMutSlice().reverse();
        self.calls.asMutSlice().reverse();
    }

    private function touch(self: &mut Assigner, id: u32, at: u32, isWrite: bool, isAnywhere: bool, cost: f32, block: u32): void {
        self.touches[id].push(Touch { at: at, isWrite: isWrite, isAnywhere: isAnywhere, cost: cost, block: block });
    }

    private function change(self: &mut Assigner, value: Value, number: u32): void {
        const at = number * SPAN;
        if (isCall(value.op)) {
            self.calls.push(number);
            self.changes.push(Change { range: Range { start: at + DURING, end: at + WRITE }, registers: self.bank.lost });
            return;
        }
        const work = workOf(self.graph, &self.plan.isFolded, value);
        if (work == Work.None) { return; }
        const changes = self.asm.changes(work);
        if (changes.late != 0) { self.changes.push(Change { range: Range { start: at + DURING, end: at + WRITE + 1 }, registers: changes.late }); }
        if (changes.during != 0) { self.changes.push(Change { range: Range { start: at + DURING, end: at + WRITE }, registers: changes.during }); }
        if (changes.early != 0) { self.changes.push(Change { range: Range { start: at, end: at + WRITE }, registers: changes.early }); }
    }

    private function hintAt(self: &mut Assigner, id: u32, location: u32, cost: f32): void {
        if ((location & ON_STACK) != 0) { return; }
        const register = location >= FLOATS ? location : self.asm.canonical(location);
        self.hints[id].push((register, cost));
    }

    private function hint(self: &mut Assigner, id: u32, value: Value, cost: f32): void {
        match (value.op) {
            Parameter | Result => { self.hintAt(id, value.number as u32, cost); },
            Call | CallPointer => {
                for (let n: usize = 0; n < self.graph.lists[value.list].length; n += 2) { self.hintAt(self.graph.lists[value.list][n + 1], self.graph.lists[value.list][n], cost); }
            },
            Phi => {
                for (const n of 0..self.graph.lists[value.list].length) {
                    const other = self.graph.lists[value.list][n];
                    if (isFixed(self.graph.values[other].op)) { continue; }
                    self.befriend(id, other, self.costs[self.graph.blocks[value.block].from[n]]);
                }
            },
            Load | Compare | CompareFloats | FromBits | ToBits | FromInteger | ToInteger | Slot | Text => {},
            _ => {
                if (value.type == Type.None || value.a == 0 || self.plan.isFolded[value.a] || isFloat(self.graph.values[value.a].type) != isFloat(value.type)) { return; }
                self.befriend(id, value.a, cost * 0.5);
            },
        }
    }

    private function befriend(self: &mut Assigner, id: u32, other: u32, cost: f32): void {
        self.friends[id].push((other, cost));
        self.friends[other].push((id, cost));
    }

    // Groups

    private function groupOf(self: &Assigner, id: u32): u32 {
        let at = id;
        while (self.homes.groups[at] != at) { at = self.homes.groups[at]; }
        return at;
    }

    private function join(self: &mut Assigner): void {
        let wishes = Vector<(f32, u32, u32)>.new();
        for (const block of &self.plan.order) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if (self.homes.numbers[*id] == NONE) { continue; }
                if (value.op == Do.Narrow && !self.plan.isFolded[value.a]) { wishes.push((self.costs[*block], *id, value.a)); }
                if (value.op != Do.Phi || value.kind == APART) { continue; }
                for (const n of 0..self.graph.lists[value.list].length) {
                    const other = self.graph.lists[value.list][n];
                    if (!self.plan.isFolded[other]) { wishes.push((self.costs[self.graph.blocks[*block].from[n]], *id, other)); }
                }
            }
        }
        wishes.asMutSlice().sortBy((a, b) => b.0.compare(&a.0));
        for (const (_, id, other) of &wishes) {
            const (left, right) = (self.groupOf(*id), self.groupOf(*other));
            if (left == right || doMeet(&self.ranges[left], &self.ranges[right])) { continue; }
            self.ranges[left] = merged(&self.ranges[left], &self.ranges[right]);
            const (touches, hints, friends) = (self.touches[right].clone(), self.hints[right].clone(), self.friends[right].clone());
            self.touches[left].append(&touches);
            self.hints[left].append(&hints);
            self.friends[left].append(&friends);
            self.homes.groups[right] = left;
        }
        for (const id of 0..self.homes.groups.length as u32) { const own = self.groupOf(id); self.homes.groups[id] = own; }
    }

    // Registers

    private function add(self: &mut Assigner, group: u32, ranges: Vector<Range>, cost: f32, level: u32, isLoaded: bool): void {
        let length: u32 = 0;
        for (const range of &ranges) { length += range.end - range.start; }
        const weight = level == SINGLE ? ALWAYS : cost / (length as f32 / SPAN as f32 + 10.0);
        const id = self.homes.intervals.length as u32;
        self.homes.intervals.push(Interval { group: group, ranges: ranges, weight: weight, cost: cost, register: NONE, level: level, isLoaded: isLoaded });
        self.homes.pieces[group].push(id);
        self.queue.push(Wish { weight: weight, interval: id });
    }

    private function assign(self: &mut Assigner): void {
        for (const id of 0..self.homes.groups.length as u32) {
            if (self.homes.groups[id] != id || self.ranges[id].isEmpty()) { continue; }
            let cost: f32 = 0.0;
            for (const touch of &self.touches[id]) { cost += touch.cost; }
            const ranges = self.ranges[id].clone();
            self.add(id, ranges, cost, 0, false);
        }
        while (self.queue.pop() is Some(wish)) { self.place(wish.interval); }
    }

    // Registers that no instruction changes while an interval lives.
    private function allowed(self: &Assigner, interval: &Interval): u64 {
        const isVector = isFloat(self.graph.values[interval.group].type);
        const isWide = self.graph.values[interval.group].type == Type.Vector;
        let out = self.bank.usable & (isVector ? 0xFFFFFFFF00000000 as u64 : 0xFFFFFFFF);
        for (const range of &interval.ranges) {
            // The first change that ends behind the start
            let (low, high) = (0 as usize, self.changes.length);
            while (low < high) {
                const middle = (low + high) / 2;
                if (self.changes[middle].range.end <= range.start) { low = middle + 1; } else { high = middle; }
            }
            while (low < self.changes.length && self.changes[low].range.start < range.end) {
                if (self.changes[low].range.end > range.start) {
                    out &= ~self.changes[low].registers;
                    // Others only preserve the lower half of a vector.
                    if (isWide && self.changes[low].registers == self.bank.lost) { out = 0; }
                }
                low += 1;
            }
        }
        return out;
    }

    // Call a function for everything that has a register during an interval.
    private function others(self: &Assigner, register: u32, interval: &Interval, out: &mut Vector<u32>): void {
        out.clear();
        const taken = &self.taken[register];
        for (const range of &interval.ranges) {
            let low = firstAfter(taken, range.start);
            while (low < taken.length && taken[low].range.start < range.end) {
                if (!out.contains(&taken[low].interval)) { out.push(taken[low].interval); }
                low += 1;
            }
        }
    }

    private function isFree(self: &Assigner, register: u32, interval: &Interval): bool {
        const taken = &self.taken[register];
        for (const range of &interval.ranges) {
            const low = firstAfter(taken, range.start);
            if (low < taken.length && taken[low].range.start < range.end) { return false; }
        }
        return true;
    }

    private function place(self: &mut Assigner, id: u32): void {
        const interval = &self.homes.intervals[id];
        if (interval.register != NONE) { return; }
        const allowed = self.allowed(interval);
        const isWhole = interval.level == 0;
        let scores = [0.0 as f32; 64];
        for (const (register, cost) of &self.hints[interval.group]) { if (*register < 64) { scores[*register] += *cost; } }
        for (const (friend, cost) of &self.friends[interval.group]) {
            for (const piece of &self.homes.pieces[self.homes.groups[*friend]]) {
                const register = self.homes.intervals[*piece].register;
                if (register != NONE && self.homes.intervals[*piece].level == 0) { scores[register] += *cost; }
            }
        }
        let (best, most) = (NONE, -1000000.0 as f32);
        for (const register of 0..64 as u32) {
            const bit = 1 as u64 << register as u64;
            if ((allowed & bit) == 0 || !self.isFree(register, interval)) { continue; }
            let score = scores[register];
            // Others need these for arguments.
            if ((self.bank.passing & bit) != 0) { score -= 0.001; }
            if ((self.bank.lost & bit) == 0 && (self.homes.used & bit) == 0) {
                // The function has to preserve it.
                if (isWhole && interval.cost < 2.0) { continue; }
                score -= 2.0;
            }
            if (score > most) { best = register; most = score; }
        }
        if (best != NONE) { self.take(id, best); return; }
        // Take a register from something less important.
        let least = interval.weight;
        let found = Vector<u32>.new();
        for (const register of 0..64 as u32) {
            if ((allowed >> register as u64 & 1) == 0) { continue; }
            self.others(register, interval, &mut found);
            let weight: f32 = 0.0;
            for (const other of &found) { weight = weight.max(self.homes.intervals[*other].weight); }
            if (weight < least) { best = register; least = weight; }
        }
        if (best == NONE) { self.spill(id); return; }
        self.others(best, interval, &mut found);
        for (const other of &found) {
            self.release(*other);
            self.queue.push(Wish { weight: self.homes.intervals[*other].weight, interval: *other });
        }
        self.take(id, best);
    }

    private function take(self: &mut Assigner, id: u32, register: u32): void {
        self.homes.intervals[id].register = register;
        self.homes.used |= 1 as u64 << register as u64;
        for (const n of 0..self.homes.intervals[id].ranges.length) {
            const range = self.homes.intervals[id].ranges[n];
            const at = firstAfter(&self.taken[register], range.start);
            self.taken[register].insert(at, Taken { range: range, interval: id });
        }
    }

    private function release(self: &mut Assigner, id: u32): void {
        const register = self.homes.intervals[id].register;
        self.taken[register].retain((item) => item.interval != id);
        self.homes.intervals[id].register = NONE;
    }

    // Keep a group in memory, and load it for each piece of code that uses it.
    private function spill(self: &mut Assigner, id: u32): void {
        const (group, level) = (self.homes.intervals[id].group, self.homes.intervals[id].level);
        if (level == SINGLE) { self.homes.hasFailed = true; return; }
        let touches = Vector<Touch>.new();
        if (level == 0) {
            self.homes.pieces[group].clear();
            if (!isFixed(self.graph.values[group].op) && self.homes.words[group] == NONE) {
                self.homes.words[group] = self.homes.wordCount as u32;
                self.homes.wordCount += self.graph.values[group].type == Type.Vector ? 2 : 1;
            }
            for (const touch of &self.touches[group]) { if (!touch.isAnywhere) { touches.push(*touch); } }
        } else {
            self.homes.pieces[group].retain((piece) => *piece != id);
            const range = self.homes.intervals[id].ranges[0];
            for (const touch of &self.touches[group]) {
                const moment = touch.at * SPAN + (touch.isWrite ? WRITE : READ);
                if (!touch.isAnywhere && range.start <= moment && moment < range.end) { touches.push(*touch); }
            }
        }
        touches.asMutSlice().sortBy((a, b) => a.at != b.at ? a.at.compare(&b.at) : (a.isWrite as i32).compare(&(b.isWrite as i32)));
        let first: usize = 0;
        while (first < touches.length) {
            let last = first;
            let cost = touches[first].cost;
            while (last + 1 < touches.length) {
                const (own, next) = (touches[last], touches[last + 1]);
                const isApart = match (level) { 0 => next.block != own.block || self.hasCall(own.at, next.at), 1 => next.at - own.at > NEAR, _ => true };
                if (next.at != own.at && isApart) { break; }
                cost += next.cost;
                last += 1;
            }
            const isLoaded = !touches[first].isWrite;
            const start = isLoaded ? touches[first].at * SPAN - 1 : touches[first].at * SPAN + WRITE;
            const end = touches[last].at * SPAN + (touches[last].isWrite ? WRITE + 1 : DURING);
            const isShort = touches[first].at == touches[last].at;
            self.add(group, [Range { start: start, end: end }].toVector(), cost, isShort ? SINGLE : level + 1, isLoaded);
            first = last + 1;
        }
    }

    private function hasCall(self: &Assigner, from: u32, to: u32): bool {
        let (low, high) = (0 as usize, self.calls.length);
        while (low < high) {
            const middle = (low + high) / 2;
            if (self.calls[middle] < from) { low = middle + 1; } else { high = middle; }
        }
        return low < self.calls.length && self.calls[low] <= to;
    }

    private function finish(self: &mut Assigner): void {
        for (const interval of &self.homes.intervals) {
            if (!interval.isLoaded || interval.register == NONE) { continue; }
            self.homes.loads.push(((interval.ranges[0].start + 1) / SPAN, interval.group, interval.register));
        }
        self.homes.loads.asMutSlice().sortBy((a, b) => a.0.compare(&b.0));
    }
}

function hasBit(words: &Vector<u64>, id: u32): bool { return (words[id / 64] >> (id % 64) as u64 & 1) != 0; }

function setBit(words: &mut Vector<u64>, id: u32): void { words[id / 64] |= 1 as u64 << (id % 64) as u64; }

// The first entry that ends behind a moment.
function firstAfter(taken: &Vector<Taken>, moment: u32): usize {
    let (low, high) = (0 as usize, taken.length);
    while (low < high) {
        const middle = (low + high) / 2;
        if (taken[middle].range.end <= moment) { low = middle + 1; } else { high = middle; }
    }
    return low;
}

// Whether two lists of ranges have a moment in common.
function doMeet(left: &Vector<Range>, right: &Vector<Range>): bool {
    let (n, k) = (0 as usize, 0 as usize);
    while (n < left.length && k < right.length) {
        if (left[n].end <= right[k].start) { n += 1; } else if (right[k].end <= left[n].start) { k += 1; } else { return true; }
    }
    return false;
}

function merged(left: &Vector<Range>, right: &Vector<Range>): Vector<Range> {
    let out = Vector<Range>.new();
    let (n, k) = (0 as usize, 0 as usize);
    while (n < left.length || k < right.length) {
        const isLeft = k == right.length || n < left.length && left[n].start < right[k].start;
        const next = isLeft ? left[n] : right[k];
        if (isLeft) { n += 1; } else { k += 1; }
        if (out.length > 0 && out[out.length - 1].end == next.start) { out[out.length - 1].end = next.end; } else { out.push(next); }
    }
    return out;
}
