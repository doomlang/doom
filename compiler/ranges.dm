// Removes checks from loops.
//
// The index of a loop only grows, so a single comparison before the loop can
// tell that all its checks will pass. Then a copy of the loop without checks
// runs. Otherwise the original runs, and fails at the right moment.
import { Compiler } from "./compiler.dm";
import { conditionFrom, Do, End, Graph, isFixed, Loops, NOTHING, Paths, Type, Value } from "./graph.dm";
import { entrance } from "./loops.dm";
import { Condition, opposite } from "./machine.dm";
import { EXACT, tidy } from "./simplify.dm";
import { copyLoop, separate } from "./unroll.dm";

// Loops with more weight stay alone, and so do functions.
const HEAVIEST: usize = 120;
const LIMIT: usize = 3000;

// A loop that counts from one value to another.
struct Counting {
    graph: &mut Graph;
    // Where the conditions are computed.
    before: u32;
    counter: u32;
    first: u32;
    // Every round starts below the end, or at most there.
    end: u32;
    isInclusive: bool;
    inside: Vector<bool>;
    conditions: Vector<u32>;
}

// Returns whether any loop has a copy now.
export function splitRanges(graph: &mut Graph, compiler: &Compiler): bool {
    let size = graph.weight();
    let isChanged = false;
    // Headers of loops that are finished.
    let isDone = Vector<bool>.new();
    let isOpen = true;
    while (isOpen) {
        isOpen = false;
        const paths = Paths.new(graph);
        const loops = Loops.new(graph, &paths);
        isDone.resize(graph.blocks.length, false);
        for (const n of 0..loops.list.length as u32) {
            const header = loops.list[n].header;
            if (isDone[header]) { continue; }
            isDone[header] = true;
            // Only those without others inside
            if (loops.list.iterate().some((other) => other.parent == n)) { continue; }
            let blocks = Vector<u32>.new();
            let weight: usize = 0;
            for (const block of &paths.order) {
                if (loops.of[*block] != n) { continue; }
                blocks.push(*block);
                weight += graph.weightOf(*block);
            }
            if (weight > HEAVIEST || size + weight > LIMIT || !blocks.iterate().some((block) => graph.blocks[*block].code.iterate().some((id) => isCheck(graph.values[*id])))) { continue; }
            const copy = split(graph, &blocks) ?? continue;
            isDone.resize(graph.blocks.length, false);
            isDone[copy] = true;
            size += weight;
            isChanged = true;
            // Values that were in memory for the copy get registers again.
            tidy(graph, compiler);
            isOpen = true;
            break;
        }
    }
    return isChanged;
}

function isCheck(value: Value): bool { return value.op == Do.TrapIndex || (value.op == Do.AddChecked || value.op == Do.SubtractChecked) && value.type == Type.Long && !value.isSigned; }

// Whether a value is a sum without a sign that never wraps.
function isSum(value: Value): bool { return !value.isSigned && (value.op == Do.AddChecked || value.op == Do.Add && value.kind == EXACT); }

function isDifference(value: Value): bool { return !value.isSigned && (value.op == Do.SubtractChecked || value.op == Do.Subtract && value.kind == EXACT); }

function split(graph: &mut Graph, blocks: &Vector<u32>): u32 | null {
    const header = blocks[0];
    let inside = Vector.filled(false, graph.blocks.length);
    for (const block of blocks) { inside[*block] = true; }
    const isInside = (block: u32): bool => (block as usize) < inside.length && inside[block];
    const ends = graph.blocks[header].from.iterate().filter((from) => isInside(**from)).map((from) => *from).collect();
    if (ends.length != 1) { return null; }
    // The last block decides about another round.
    const last = &graph.blocks[ends[0]];
    if (last.end != End.Branch || isInside(last.yes) == isInside(last.no)) { return null; }
    const test = graph.values[last.test];
    if (test.op != Do.Compare || test.size != 8) { return null; }
    const way = graph.blocks[header].from.iterate().findIndex((from) => *from == ends[0]) ?? return null;
    const condition = isInside(last.yes) ? conditionFrom(test.kind) : opposite(conditionFrom(test.kind));
    // The next index is below the end, or the end is not below it.
    const isInclusive = condition == Condition.AboveEqual;
    if (!isInclusive && condition != Condition.Below) { return null; }
    const (next, end) = isInclusive ? (test.b, test.a) : (test.a, test.b);
    if (!isFixed(graph.values[end].op) && isInside(graph.values[end].block)) { return null; }
    const counter = graph.blocks[header].code.iterate().find((id) => graph.values[**id].op == Do.Phi && graph.lists[graph.values[**id].list][way] == next);
    if (counter == null) { return null; }
    const step = graph.values[next];
    const distance = step.a == *counter! ? step.b : step.a;
    if (!isSum(step) || step.a != *counter! && step.b != *counter! || !isFixed(graph.values[distance].op) && isInside(graph.values[distance].block)) { return null; }
    const index = *counter!;

    separate(graph, blocks, isInside);
    const before = entrance(graph, header, isInside);
    const entry = graph.blocks[header].from.iterate().findIndex((from) => *from == before) ?? return null;
    const first = graph.lists[graph.values[index].list][entry];
    let work = Counting { graph: graph, before: before, counter: index, first: first, end: end, isInclusive: isInclusive, inside: inside, conditions: Vector.new() };
    let removed = Vector<u32>.new();
    for (const block of blocks) {
        for (const id of work.graph.blocks[*block].code.clone().intoIterator()) { if (isCheck(work.graph.values[id]) && work.passes(id)) { removed.push(id); } }
    }
    // Every access has some, so a few are not worth a copy.
    if (removed.isEmpty()) { return Some(header); }
    const start = isInclusive ? work.compare(Condition.AboveEqual, end, first) : work.compare(Condition.Below, first, end);
    let all = start;
    for (const item of work.conditions.clone().intoIterator()) { all = work.add(Value { ...NOTHING, op: Do.And, type: Type.Short, a: all, b: item }); }

    // The copy is made without these checks, and the original gets them back.
    let saved = Vector<Value>.new();
    for (const id of &removed) {
        const value = graph.values[*id];
        saved.push(value);
        graph.values[*id] = match (value.op) {
            AddChecked => { ...value, op: Do.Add, kind: EXACT, number: 0, node: 0, c: 0, size: 0 },
            SubtractChecked => { ...value, op: Do.Subtract, kind: EXACT, number: 0, node: 0, c: 0, size: 0 },
            _ => { ...NOTHING, block: value.block },
        };
    }
    const copy = copyLoop(graph, blocks, before, true);
    for (const n of 0..removed.length) { graph.values[removed[n]] = saved[n]; }
    graph.branch(before, all, copy, header);
    return Some(copy);
}

extend Counting {
    private function add(self: &mut Counting, value: Value): u32 { return self.graph.append(self.before, value); }

    private function compare(self: &mut Counting, condition: Condition, a: u32, b: u32): u32 {
        return self.add(Value { ...NOTHING, op: Do.Compare, type: Type.Short, kind: condition as u8, size: 8, a: a, b: b });
    }

    private function isSame(self: &Counting, id: u32): bool {
        const value = self.graph.values[id];
        return isFixed(value.op) || (value.block as usize) >= self.inside.length || !self.inside[value.block];
    }

    // Find the conditions that let a check pass in every round.
    private function passes(self: &mut Counting, id: u32): bool {
        const count = self.conditions.length;
        const value = self.graph.values[id];
        if (value.op != Do.TrapIndex) {
            if (self.boundOf(id, true, 4) != null) { return true; }
        } else if (self.isSame(value.b) && !self.isSame(value.a) && self.boundOf(value.a, true, 4) is Some(bound)) {
            const fits = self.isInclusive ? self.compare(Condition.Below, bound, value.b) : self.compare(Condition.AboveEqual, value.b, bound);
            self.conditions.push(fits);
            return true;
        }
        self.conditions.truncate(count);
        return false;
    }

    // What a value would be with the index at the end, or at the start. Values
    // only count if they grow with the index and stay in their type, which adds
    // conditions.
    private function boundOf(self: &mut Counting, id: u32, isEnd: bool, depth: u32): u32 | null {
        if (id == self.counter) { return Some(isEnd ? self.end : self.first); }
        const value = self.graph.values[id];
        if (depth == 0 || value.type != Type.Long || self.isSame(id)) { return null; }
        if (isSum(value)) {
            const (inner, other) = self.isSame(value.b) ? (value.a, value.b) : (value.b, value.a);
            if (!self.isSame(other)) { return null; }
            const bound = self.boundOf(inner, isEnd, depth - 1) ?? return null;
            const sum = self.add(Value { ...NOTHING, op: Do.Add, type: Type.Long, a: bound, b: other });
            const fits = self.compare(Condition.AboveEqual, sum, other);
            self.conditions.push(fits);
            return Some(sum);
        }
        if (isDifference(value) && self.isSame(value.b)) {
            const low = self.boundOf(value.a, false, depth - 1) ?? return null;
            const fits = self.compare(Condition.AboveEqual, low, value.b);
            self.conditions.push(fits);
            const bound = isEnd ? self.boundOf(value.a, true, depth - 1) ?? return null : low;
            return Some(self.add(Value { ...NOTHING, op: Do.Subtract, type: Type.Long, a: bound, b: value.b }));
        }
        return null;
    }
}
