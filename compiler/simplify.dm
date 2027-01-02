// Makes the values of a graph simpler.
//
// One walk visits every block after those that dominate it. It computes what
// is known already, finds equal values, follows values through memory, and
// remembers what the branches and checks before a place say. Checks that
// cannot fail disappear this way.
import { answerAt, Question } from "./answers.dm";
import { clean, lift, sweep } from "./flow.dm";
import { promote } from "./promote.dm";
import { Compiler, NO_METHOD } from "./compiler.dm";
import { conditionFrom, Do, End, Graph, hasFirst, isCall, isFixed, isPure, Loops, NOTHING, NOWHERE, Paths, renamed, Type, Value } from "./graph.dm";
import { Condition, opposite } from "./machine.dm";
import { Helper } from "./native.dm";
import { Symbol, symbolKey } from "./units.dm";
import { bitCast, truncate } from "std/core/intrinsics";
import { replace } from "std/memory";

// What a place in memory holds.
struct Known {
    // The value with the address, or the number of a slot with `SLOT`.
    base: u64;
    offset: u64;
    size: u8;
    isSigned: bool;
    value: u32;
}

const SLOT: u64 = 1 << 32;
// In place of an address: the value is a comparison of text that happened.
const COMPARED: u64 = 1 << 33;
// Places that are remembered at once.
const MOST_KNOWN: usize = 40;

// What holds for a value in some blocks.
enum Fact {
    // There is a larger and a smaller number, with and without a sign.
    Below, Less, Above, Greater,
    NotZero,
    // It has no sign, and comparing says so.
    NotNegative,
}

struct Simplifier {
    graph: &mut Graph;
    paths: &Paths;
    compiler: &Compiler;
    map: Vector<u32>;
    equal: Map<(u64, u64, u64), u32>;
    // Comparisons with a known answer: the block where it holds from, and the
    // answer.
    answers: Map<(u64, u64), Vector<(u32, bool)>>;
    facts: Map<u64, Vector<u32>>;
    // Whether the address of a slot can be known elsewhere.
    isShared: Vector<bool>;
    memory: Vector<Known>;
    block: u32;
    code: Vector<u32>;
    // Constants, which go to the start of the function.
    constants: Vector<u32>;
    isChanged: bool;
    // What memory holds at the end of each block
    states: Vector<Vector<Known>>;
    // Whether several ways lead here, and nothing has written to memory since.
    isFresh: bool;
}

// Take variables out of memory and fold what is known.
export function tidy(graph: &mut Graph, compiler: &Compiler): bool {
    const paths = Paths.new(graph);
    const isPromoted = promote(graph, &paths);
    const isSimpler = simplify(graph, &paths, compiler);
    sweep(graph);
    return clean(graph) || isPromoted || isSimpler;
}

// Returns whether anything became simpler.
export function simplify(graph: &mut Graph, paths: &Paths, compiler: &Compiler): bool {
    lift(graph);
    const loops = Loops.new(graph, paths);
    const isShared = sharedSlots(graph);
    let work = Simplifier {
        graph: graph, paths: paths, compiler: compiler, map: Vector.new(), equal: Map.new(), answers: Map.new(), facts: Map.new(), isShared: isShared,
        memory: Vector.new(), block: 0, code: Vector.new(), constants: Vector.new(), isChanged: false,
        states: Vector.new(), isFresh: false,
    };
    work.run(&loops);
    return work.isChanged;
}

// Slots whose address is used for more than access.
export function sharedSlots(graph: &Graph): Vector<bool> {
    let out = Vector.filled(false, graph.slots.length);
    let inputs = Vector<u32>.new();
    const mark = (id: u32, list: &mut Vector<bool>): void => { if (graph.values[id].op == Do.Slot) { list[graph.values[id].a] = true; } };
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            const value = graph.values[*id];
            match (value.op) {
                Load | Copy | Clear => {},
                Store => { mark(value.b, &mut out); },
                _ => {
                    graph.inputs(*id, &mut inputs);
                    for (const other of &inputs) { mark(*other, &mut out); }
                },
            }
        }
        if (block.list == 0) { continue; }
        const list = &graph.lists[block.list];
        for (let n: usize = 1; n < list.length; n += 2) { mark(list[n], &mut out); }
    }
    return out;
}

// What a loop writes.
struct Writes {
    isAnything: bool;
    isPointer: bool;
    slots: Vector<u32>;
}

// The lower bytes of a number, extended to 64 bits.
export function extended(value: u64, size: u64, isSigned: bool): u64 {
    if (size >= 8) { return value; }
    const shift = 64 - size * 8;
    const high = value << shift;
    return isSigned ? truncate<u64, i64>(truncate<i64, u64>(high) >> shift as i64) : high >> shift;
}

export function bytesOf(type: Type): u64 { return type == Type.Long || type == Type.Double ? 8 : 4; }

function isFloat(type: Type): bool { return type == Type.Single || type == Type.Double; }

// Whether a condition holds between two numbers of a size.
export function holds(condition: Condition, left: u64, right: u64, size: u64): bool {
    const (a, b) = (extended(left, size, false), extended(right, size, false));
    const (c, d) = (truncate<i64, u64>(extended(left, size, true)), truncate<i64, u64>(extended(right, size, true)));
    return match (condition) {
        Equal => a == b, NotEqual => a != b, Below => a < b, AboveEqual => a >= b, Above => a > b, BelowEqual => a <= b,
        Less => c < d, GreaterEqual => c >= d, Greater => c > d, _ => c <= d,
    };
}

// The condition for exchanged sides.
function mirrored(condition: Condition): Condition {
    return match (condition) {
        Below => Condition.Above, Above => Condition.Below, AboveEqual => Condition.BelowEqual, BelowEqual => Condition.AboveEqual,
        Less => Condition.Greater, Greater => Condition.Less, GreaterEqual => Condition.LessEqual, LessEqual => Condition.GreaterEqual,
        _ => condition,
    };
}

extend Simplifier {
    private function run(self: &mut Simplifier, loops: &Loops): void {
        self.map = Vector.filled(0 as u32, self.graph.values.length);
        let writes = Vector<Writes>.new();
        for (const n of 0..loops.list.length) { const own = self.writesOf(&loops.list[n].blocks); writes.push(own); }
        for (const _ of 0..self.graph.blocks.length) { self.states.push(Vector.new()); }
        for (const place of 0..self.paths.order.length) {
            const block = self.paths.order[place];
            self.block = block;
            self.memory = self.enter(block, place, loops, &writes);
            const from = &self.graph.blocks[block].from;
            self.isFresh = from.length > 1 && from.iterate().every((before) => self.paths.isReached(*before) && (self.paths.index[*before] as usize) < place);
            self.learn(block);
            const code = replace(&mut self.graph.blocks[block].code, Vector.new());
            self.code.clear();
            for (const id of &code) { self.visit(*id); }
            const test = self.settled(renamed(&self.map, self.graph.blocks[block].test));
            self.graph.blocks[block].test = test == 0 ? 0 : self.tested(test);
            self.graph.blocks[block].code = self.code.clone();
            self.states[block] = replace(&mut self.memory, Vector.new());
        }
        self.decideWays();
        const map = replace(&mut self.map, Vector.new());
        self.graph.rename(&map);
        const code = replace(&mut self.graph.blocks[0].code, Vector.new());
        self.constants.append(&code);
        self.graph.blocks[0].code = self.constants.clone();
    }

    // A branch says what its test was on both ways. `a && b` is `a` itself
    // where `a` was false.
    private function decideWays(self: &mut Simplifier): void {
        for (const place of 0..self.paths.order.length) {
            const block = self.paths.order[place];
            for (const k of 0..self.graph.blocks[block].code.length) {
                const value = self.graph.values[self.graph.blocks[block].code[k]];
                if (value.op != Do.Phi) { continue; }
                for (const n of 0..self.graph.blocks[block].from.length) {
                    const from = self.graph.blocks[block].from[n];
                    let item = renamed(&self.map, self.graph.lists[value.list][n]);
                    if (self.paths.isReached(from) && self.graph.values[item].op == Do.Choose) {
                        const other = self.settledBetween(item, from, block);
                        if (other != item) {
                            item = other;
                            self.graph.lists[value.list][n] = item;
                            self.isChanged = true;
                        }
                    }
                    if (!self.paths.isReached(from) || self.graph.values[item].op == Do.Constant || value.type != Type.Short && value.type != Type.Long) { continue; }
                    const before = &self.graph.blocks[from];
                    let truth: bool | null = null;
                    if (before.end == End.Branch && before.yes != before.no && before.test == item) { truth = before.yes == block; } else {
                        self.block = from;
                        truth = self.answer((ALWAYS, item as u64));
                    }
                    if (truth == null || truth! && !self.isTruth(item, 4)) { continue; }
                    const known = self.constant(value.type, truth! ? 1 : 0);
                    self.graph.lists[value.list][n] = known;
                    self.isChanged = true;
                }
            }
        }
    }

    // The same as `settled` on the way from one block to another.
    private function settledBetween(self: &mut Simplifier, id: u32, from: u32, to: u32): u32 {
        self.block = from;
        const item = self.settled(id);
        const (value, before) = (self.graph.values[item], &self.graph.blocks[from]);
        if (value.op != Do.Choose || before.end != End.Branch || before.yes == before.no) { return item; }
        const (own, test) = (self.graph.values[value.a], self.graph.values[before.test]);
        let isSame = value.a == before.test;
        if (!isSame) {
            if (own.op != Do.Compare || test.op != Do.Compare) { return item; }
            const (first, isFirst) = Simplifier.answerKey(conditionFrom(own.kind), own.size, own.a, own.b);
            const (second, isSecond) = Simplifier.answerKey(conditionFrom(test.kind), test.size, test.a, test.b);
            if (first != second) { return item; }
            isSame = isFirst == isSecond;
        }
        return renamed(&self.map, (before.yes == to) == isSame ? value.b : value.c);
    }

    private function writesOf(self: &Simplifier, blocks: &Vector<u32>): Writes {
        let out = Writes { isAnything: false, isPointer: false, slots: Vector.new() };
        for (const block of blocks) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                match (value.op) {
                    Call if (isComparison(value)) => {},
                    Call | CallPointer | Atomic | Fence => { out.isAnything = true; },
                    Store | Copy | Clear => {
                        const base = self.graph.values[value.a];
                        if (base.op == Do.Slot) { out.slots.push(base.a); } else { out.isPointer = true; }
                    },
                    _ => {},
                }
            }
        }
        return out;
    }

    // What memory holds at the start of a block.
    private function enter(
        self: &Simplifier, block: u32, place: usize, loops: &Loops, writes: &Vector<Writes>,
    ): Vector<Known> {
        let befores = Vector<u32>.new();
        let isLoop = false;
        for (const before of &self.graph.blocks[block].from) {
            if (!self.paths.isReached(*before)) { continue; }
            if (self.paths.index[*before] as usize < place) { befores.push(*before); continue; }
            // Somebody can enter this loop elsewhere.
            if (!self.paths.dominates(block, *before)) { return Vector.new(); }
            isLoop = true;
        }
        if (befores.isEmpty()) { return Vector.new(); }
        let out = self.states[befores[0]].clone();
        for (const n of 1..befores.length) {
            const other = &self.states[befores[n]];
            out.retain((item) => other.iterate().some((known) => known.base == item.base && known.offset == item.offset && known.size == item.size && known.value == item.value));
        }
        if (isLoop) {
            if (loops.of[block] == NOWHERE) { return Vector.new(); }
            const own = &writes[loops.of[block]];
            const shared = own.isAnything || own.isPointer || own.slots.iterate().some((slot) => self.isShared[*slot]);
            out.retain((item) => {
                const isPrivate = (item.base & SLOT) != 0 && !self.isShared[(item.base & 0xFFFFFFFF) as u32];
                return isPrivate ? !own.slots.contains(&((item.base & 0xFFFFFFFF) as u32)) : !shared;
            });
        }
        return out;
    }

    // Values

    private function put(self: &mut Simplifier, value: Value): u32 {
        const known = self.equal.get(&keyOf(&value));
        if (known != null && self.paths.dominates(self.graph.values[*known!].block, self.block)) { return *known!; }
        const isConstant = isFixed(value.op);
        const id = self.graph.create(Value { ...value, block: isConstant ? 0 : self.block });
        if (isConstant) { self.constants.push(id); } else { self.code.push(id); }
        self.equal.set(keyOf(&value), id);
        return id;
    }

    private function constant(self: &mut Simplifier, type: Type, value: u64): u32 {
        return self.put(Value { ...NOTHING, op: Do.Constant, type: type, number: type == Type.Short ? value & 0xFFFFFFFF : value });
    }

    private function constantOf(self: &Simplifier, id: u32): u64 | null {
        const value = self.graph.values[id];
        return value.op == Do.Constant ? Some(value.number) : null;
    }

    private function isConstant(self: &Simplifier, id: u32, number: u64): bool {
        const value = self.graph.values[id];
        return value.op == Do.Constant && value.number == (value.type == Type.Short ? number & 0xFFFFFFFF : number);
    }

    private function visit(self: &mut Simplifier, id: u32): void {
        self.graph.renameInputs(id, &self.map);
        self.settleInputs(id);
        // Each step can allow another one.
        let steps = 0;
        while (steps < 8) {
            const before = self.graph.values[id];
            const other = self.fold(id);
            if (other != 0) {
                if (other != id) { self.map[id] = other; }
                self.isChanged = true;
                return;
            }
            if (self.graph.values[id] == before) { break; }
            self.isChanged = true;
            steps += 1;
        }
        const value = self.graph.values[id];
        if (value.op == Do.Nothing) { return; }
        if (isComparison(value)) {
            const same = self.sameComparison(value);
            if (same != 0) {
                self.map[id] = same;
                self.isChanged = true;
                return;
            }
        }
        // What a call leaves can only be asked for twice if it happens once.
        if (isPure(value.op) || value.op == Do.Result) {
            const known = self.equal.get(&keyOf(&value));
            if (known != null && self.paths.dominates(self.graph.values[*known!].block, self.block)) {
                self.map[id] = *known!;
                self.isChanged = true;
                return;
            }
            self.equal.set(keyOf(&value), id);
        }
        self.code.push(id);
        self.remember(id);
    }

    // Where the test of a choice is decided, nobody needs the choice.
    private function settled(self: &Simplifier, id: u32): u32 {
        let out = id;
        while (self.graph.values[out].op == Do.Choose) {
            const value = self.graph.values[out];
            const truth = self.truthOf(value.a) ?? break;
            out = renamed(&self.map, truth ? value.b : value.c);
        }
        return out;
    }

    private function settleInputs(self: &mut Simplifier, id: u32): void {
        const value = self.graph.values[id];
        if (value.op == Do.Phi) { return; }
        const a = hasFirst(value.op) ? self.settled(value.a) : value.a;
        const (b, c) = (self.settled(value.b), self.settled(value.c));
        if (a != value.a || b != value.b || c != value.c) {
            self.graph.values[id] = Value { ...value, a: a, b: b, c: c };
            self.isChanged = true;
        }
        if (value.list == 0) { return; }
        for (let n: usize = 1; n < self.graph.lists[value.list].length; n += 2) {
            const item = self.graph.lists[value.list][n];
            const other = self.settled(item);
            if (other != item) { self.graph.lists[value.list][n] = other; self.isChanged = true; }
        }
    }

    // What holds after a value.
    private function remember(self: &mut Simplifier, id: u32): void {
        const value = self.graph.values[id];
        match (value.op) {
            TrapIf => { self.assume(value.a, false, self.block); },
            TrapIndex => { self.assumeCompared(Condition.Below, 8, value.a, value.b, true, self.block); },
            AddChecked | SubtractChecked | MultiplyChecked => {
                // The same numbers give the same result, also without a check.
                self.equal.set(keyOf(&value), id);
                const plain = match (value.op) { AddChecked => Do.Add, SubtractChecked => Do.Subtract, _ => Do.Multiply };
                self.equal.set(keyOf(&Value { ...NOTHING, op: plain, type: value.type, a: value.a, b: value.b }), id);
            },
            Load | Store | Copy | Clear | Call | CallPointer | Atomic | Fence => { self.access(id); },
            _ => {},
        }
    }

    // Conditions

    // Comparisons are stored with one of three conditions.
    private function answerKey(condition: Condition, size: u8, a: u32, b: u32): ((u64, u64), bool) {
        const isNegated = condition == Condition.NotEqual || condition == Condition.GreaterEqual || condition == Condition.AboveEqual;
        const plain = isNegated ? opposite(condition) : condition;
        return ((plain as u64 << 8 | size as u64, a as u64 << 32 | b as u64), isNegated);
    }

    private function addFact(self: &mut Simplifier, id: u32, fact: Fact, block: u32): void { self.facts.getOrSet(id as u64 << 8 | fact as u64, Vector.new()).push(block); }

    private function has(self: &Simplifier, id: u32, fact: Fact): bool {
        const blocks = self.facts.get(&(id as u64 << 8 | fact as u64));
        return blocks != null && blocks!.iterate().some((block) => self.paths.dominates(*block, self.block));
    }

    // A condition is known from this block on.
    private function assume(self: &mut Simplifier, test: u32, truth: bool, block: u32): void {
        const value = self.graph.values[test];
        match (value.op) {
            Compare => { self.assumeCompared(conditionFrom(value.kind), value.size, value.a, value.b, truth, block); },
            // Both sides of these are known in one case.
            And if (truth && self.isTruth(value.a, 4) && self.isTruth(value.b, 4)) => {
                self.assume(value.a, true, block);
                self.assume(value.b, true, block);
            },
            Or if (!truth) => {
                self.assume(value.a, false, block);
                self.assume(value.b, false, block);
            },
            _ => {},
        }
        if (value.op != Do.Constant) { self.answers.getOrSet((ALWAYS, test as u64), Vector.new()).push((block, truth)); }
    }

    private function assumeCompared(self: &mut Simplifier, condition: Condition, size: u8, a: u32, b: u32, truth: bool, block: u32): void {
        const actual = truth ? condition : opposite(condition);
        const (key, isNegated) = Simplifier.answerKey(actual, size, a, b);
        self.answers.getOrSet(key, Vector.new()).push((block, !isNegated));
        if (actual == Condition.Below || actual == Condition.Less) {
            const (other, _) = Simplifier.answerKey(actual, size, b, a);
            self.answers.getOrSet(other, Vector.new()).push((block, false));
        }
        // What `n + 1` does not exceed is larger than `n`.
        if (size == 8 && (actual == Condition.Below || actual == Condition.BelowEqual) && self.isLargerSum(a)) {
            self.assumeCompared(Condition.Below, size, self.graph.values[a].a, b, true, block);
        }
        if (size == 8 && (actual == Condition.Above || actual == Condition.AboveEqual) && self.isLargerSum(b)) {
            self.assumeCompared(Condition.Below, size, self.graph.values[b].a, a, true, block);
        }
        const (first, second) = (self.graph.values[a].type, self.graph.values[b].type);
        if (bytesOf(first) != size as u64 || bytesOf(second) != size as u64) { return; }
        match (actual) {
            Below => { self.addFact(a, Fact.Below, block); self.addFact(b, Fact.Above, block); self.addFact(b, Fact.NotZero, block); },
            Less => { self.addFact(a, Fact.Less, block); self.addFact(b, Fact.Greater, block); },
            NotEqual => {
                if (self.isConstant(b, 0)) { self.addFact(a, Fact.NotZero, block); self.addFact(a, Fact.Above, block); }
                if (self.isConstant(b, 0xFFFFFFFFFFFFFFFF)) { self.addFact(a, Fact.Below, block); }
            },
            AboveEqual => { if (self.constantOf(b) is Some(number) && number > 0) { self.addFact(a, Fact.Above, block); self.addFact(a, Fact.NotZero, block); } },
            GreaterEqual => {
                if (self.constantOf(b) is Some(number)) {
                    const least = truncate<i64, u64>(extended(number, size as u64, true));
                    if (least >= 0) { self.addFact(a, Fact.NotNegative, block); }
                    if (least > 0) { self.addFact(a, Fact.NotZero, block); self.addFact(a, Fact.Above, block); }
                    self.addFact(a, Fact.Greater, block);
                }
            },
            _ => {},
        }
    }

    // Whether a number without a sign is the sum of another one and at least one.
    private function isLargerSum(self: &Simplifier, id: u32): bool {
        const value = self.graph.values[id];
        const isExact = value.op == Do.AddChecked && !value.isSigned || value.op == Do.Add && value.kind == EXACT;
        return isExact && value.type == Type.Long && (self.constantOf(value.b) ?? 0) > 0;
    }

    // The branch before a block says something if no other way leads there.
    private function learn(self: &mut Simplifier, block: u32): void {
        if (self.graph.blocks[block].from.length != 1) { return; }
        const before = self.graph.blocks[block].from[0];
        const (end, yes, no, test) = (self.graph.blocks[before].end, self.graph.blocks[before].yes, self.graph.blocks[before].no, self.graph.blocks[before].test);
        if (end != End.Branch || yes == no) { return; }
        self.assume(test, yes == block, block);
    }

    private function answer(self: &Simplifier, key: (u64, u64)): bool | null {
        const list = self.answers.get(&key) ?? return null;
        for (const (block, truth) of list) { if (self.paths.dominates(*block, self.block)) { return *truth; } }
        return null;
    }

    // The answer of a test, or of a comparison between the same numbers.
    private function truthOf(self: &Simplifier, test: u32): bool | null {
        const known = self.answer((ALWAYS, test as u64));
        const value = self.graph.values[test];
        if (known != null || value.op != Do.Compare) { return known; }
        const (key, isNegated) = Simplifier.answerKey(conditionFrom(value.kind), value.size, value.a, value.b);
        const answer = self.answer(key) ?? return null;
        return answer != isNegated;
    }

    // What a branch or check tests, without what has no influence.
    private function tested(self: &mut Simplifier, test: u32): u32 {
        const value = self.graph.values[test];
        const known = self.answer((ALWAYS, test as u64));
        if (known != null && value.op != Do.Constant) { self.isChanged = true; return self.constant(Type.Short, known! ? 1 : 0); }
        // Comparing a truth value with zero changes nothing.
        if (value.op == Do.Compare && conditionFrom(value.kind) == Condition.NotEqual && value.size == 4 && self.isConstant(value.b, 0)) { self.isChanged = true; return value.a; }
        return test;
    }

    // Whether a value is always 0 or 1.
    private function isTruth(self: &Simplifier, id: u32, depth: u32): bool {
        const value = self.graph.values[id];
        return match (value.op) {
            Compare | CompareFloats => true,
            Constant => value.number <= 1,
            And | Or | Xor => depth > 0 && self.isTruth(value.a, depth - 1) && self.isTruth(value.b, depth - 1),
            Phi => depth > 0 && self.graph.lists[value.list].iterate().every((item) => *item == id || self.isTruth(renamed(&self.map, *item), depth - 1)),
            _ => false,
        };
    }

    // The largest number that a value can be, without a sign.
    private function limit(self: &Simplifier, id: u32, depth: u32): u64 {
        const value = self.graph.values[id];
        const all: u64 = bytesOf(value.type) == 8 ? 0xFFFFFFFFFFFFFFFF : 0xFFFFFFFF;
        if (depth == 0) { return value.op == Do.Constant ? value.number : all; }
        return match (value.op) {
            Constant => value.number,
            Compare | CompareFloats => 1,
            And => self.limit(value.a, depth - 1).min(self.limit(value.b, depth - 1)),
            Load | Extend if (!value.isSigned && value.size < 8) => {
                const own = 0xFFFFFFFFFFFFFFFF as u64 >> (64 - value.size as u64 * 8);
                const inner = value.op == Do.Extend ? self.limit(value.a, depth - 1) : own;
                own.min(inner)
            },
            ShiftRightUnsigned => match (self.constantOf(value.b)) { Some(count) => all >> (count & 63), None => all },
            Divide if (!value.isSigned) => match (self.constantOf(value.b)) { Some(divisor) => self.limit(value.a, depth - 1) / divisor.max(1), None => all },
            Remainder if (!value.isSigned) => match (self.constantOf(value.b)) { Some(divisor) => self.limit(value.a, depth - 1).min(divisor.max(1) - 1), None => all },
            Add | AddChecked | Multiply | MultiplyChecked | ShiftLeft | Or | Xor => self.limitOfResult(value, all, depth - 1),
            Subtract | SubtractChecked if (isExactDifference(value)) => {
                const most = self.limit(value.a, depth - 1);
                most.saturatingSub(self.constantOf(value.b) ?? 0)
            },
            Phi => self.limitOfChoice(id, value, all, depth - 1),
            CountBits => 64,
            Choose => self.limit(value.b, depth - 1).max(self.limit(value.c, depth - 1)),
            Narrow => self.limit(value.a, depth - 1).min(0xFFFFFFFF),
            _ => all,
        };
    }

    private function limitOfResult(self: &Simplifier, value: Value, all: u64, depth: u32): u64 {
        const isSum = value.op == Do.Add || value.op == Do.AddChecked;
        const (first, second) = (self.limit(value.a, depth), value.op == Do.ShiftLeft ? 0 : self.limit(value.b, depth));
        if (first == all || second == all) { return all; }
        const result: u64 | null = match (value.op) {
            Or | Xor => Some(0xFFFFFFFFFFFFFFFF as u64 >> (first | second | 1).leadingZeros() as u64),
            ShiftLeft => {
                const count = self.constantOf(value.b) ?? return all;
                count < first.leadingZeros() as u64 ? Some(first << count) : null
            },
            _ => isSum ? first.checkedAdd(second) : first.checkedMul(second),
        };
        return result == null ? all : result!.min(all);
    }

    // A number that only gets smaller in a loop stays below its first value.
    private function limitOfChoice(self: &Simplifier, id: u32, value: Value, all: u64, depth: u32): u64 {
        const list = &self.graph.lists[value.list];
        if (list.length > 3) { return all; }
        let most: u64 = 0;
        for (const item of list) {
            let own = renamed(&self.map, *item);
            for (const _ of 0..4) {
                if (own == id || !isExactDifference(self.graph.values[own])) { break; }
                own = renamed(&self.map, self.graph.values[own].a);
            }
            if (own == id) { continue; }
            most = most.max(self.limit(renamed(&self.map, *item), depth));
            if (most >= all) { return all; }
        }
        return most;
    }

    // Whether the sign of a value is never set.
    private function isNotNegative(self: &Simplifier, id: u32, depth: u32): bool {
        const value = self.graph.values[id];
        const largest: u64 = bytesOf(value.type) == 8 ? 0x7FFFFFFFFFFFFFFF : 0x7FFFFFFF;
        if (self.limit(id, 3) <= largest || self.has(id, Fact.NotNegative)) { return true; }
        if (depth == 0) { return false; }
        return match (value.op) {
            // A sum of such numbers stays positive, unless it wraps.
            Add | AddChecked | MultiplyChecked if (value.isSigned && (value.op != Do.Add || value.kind == EXACT)) => {
                self.isNotNegative(value.a, depth - 1) && self.isNotNegative(value.b, depth - 1)
            },
            Divide | Remainder if (value.isSigned) => self.isNotNegative(value.a, depth - 1) && self.isNotNegative(value.b, depth - 1),
            Extend if (value.isSigned) => self.isNotNegative(value.a, depth - 1) && value.size as u64 == bytesOf(self.graph.values[value.a].type),
            // Loops add to a number that had no sign before.
            Phi => self.graph.lists[value.list].iterate().every((item) => {
                const other = renamed(&self.map, *item);
                if (other == id) { return true; }
                const inner = self.graph.values[other];
                const isStep = (inner.op == Do.AddChecked || inner.op == Do.Add && inner.kind == EXACT) && inner.isSigned;
                if (isStep && renamed(&self.map, inner.a) == id) { return self.isNotNegative(renamed(&self.map, inner.b), 0); }
                return self.isNotNegative(other, depth - 1);
            }),
            _ => false,
        };
    }

    // Whether a value is the same after extending its lower bytes.
    private function isExtended(self: &Simplifier, id: u32, size: u8, isSigned: bool, depth: u32): bool {
        const value = self.graph.values[id];
        if (size as u64 >= bytesOf(value.type)) { return true; }
        if (value.op == Do.Constant) { return extended(value.number, size as u64, isSigned) == extended(value.number, bytesOf(value.type), isSigned); }
        const bits = size as u64 * 8;
        if (self.limit(id, 3) < 1 as u64 << (isSigned ? bits - 1 : bits)) { return true; }
        return match (value.op) {
            Load | Extend | AddChecked | SubtractChecked | MultiplyChecked => {
                value.isSigned == isSigned && value.size <= size || !value.isSigned && value.size < size && (value.op == Do.Load || value.op == Do.Extend)
            },
            Phi => depth > 0 && self.graph.lists[value.list].iterate().every((item) => *item == id || self.isExtended(renamed(&self.map, *item), size, isSigned, depth - 1)),
            Choose => depth > 0 && self.isExtended(value.b, size, isSigned, depth - 1) && self.isExtended(value.c, size, isSigned, depth - 1),
            _ => false,
        };
    }

    // Folding

    // Returns another value with the same result, or zero. It can also change
    // the value itself.
    private function fold(self: &mut Simplifier, id: u32): u32 {
        const value = self.graph.values[id];
        return match (value.op) {
            Add | Multiply | And | Or | Xor | AddChecked | MultiplyChecked if (self.shouldSwap(value.a, value.b)) => {
                self.graph.values[id].a = value.b;
                self.graph.values[id].b = value.a;
                0
            },
            Add | Subtract | Multiply | And | Or | Xor | ShiftLeft | ShiftRight | ShiftRightUnsigned | MultiplyHigh => self.foldInteger(id, value),
            Divide | Remainder => self.foldDivision(id, value),
            AddChecked | SubtractChecked | MultiplyChecked => self.foldChecked(id, value),
            Extend => self.foldExtend(id, value),
            Narrow => self.foldNarrow(id, value),
            Compare => self.foldCompare(id, value),
            CompareFloats => self.answered(id),
            Choose => self.foldChoose(id, value),
            Phi => self.foldPhi(id, value),
            FloatAdd | FloatSubtract | FloatMultiply | FloatDivide | FloatNegate | Convert | FromInteger | FromBits | ToBits => self.foldFloat(id, value),
            Increment | CountBits | SwapBytes | RotateRight | TakeBits => 0,
            TrapIf => {
                const test = self.tested(value.a);
                if (self.isConstant(test, 0)) { self.graph.values[id].op = Do.Nothing; } else { self.graph.values[id].a = test; }
                0
            },
            TrapIndex => {
                const (left, right) = (self.constantOf(value.a), self.constantOf(value.b));
                const (key, _) = Simplifier.answerKey(Condition.Below, 8, value.a, value.b);
                const isFine = self.answer(key) == true || left != null && right != null && left! < right! || right != null && self.limit(value.a, 3) < right!;
                if (isFine) { self.graph.values[id].op = Do.Nothing; }
                0
            },
            CallPointer => {
                const target = self.graph.values[value.a];
                if (target.op == Do.Address) { self.graph.values[id] = Value { ...value, op: Do.Call, a: 0, number: target.number }; }
                0
            },
            Load | Store => self.foldAccess(id, value),
            _ => 0,
        };
    }

    // Constants go to the right, and values have one order.
    private function shouldSwap(self: &Simplifier, a: u32, b: u32): bool {
        const (left, right) = (self.graph.values[a].op == Do.Constant, self.graph.values[b].op == Do.Constant);
        if (left != right) { return left; }
        return a > b && self.graph.values[b].op != Do.Constant;
    }

    private function foldInteger(self: &mut Simplifier, id: u32, value: Value): u32 {
        const (type, bits) = (value.type, bytesOf(value.type) * 8);
        const (left, right) = (self.constantOf(value.a), self.constantOf(value.b));
        const first = self.graph.values[value.a];
        if (left != null && right != null) {
            const (a, b) = (left!, right!);
            const size = bits / 8;
            const signed = truncate<i64, u64>(extended(a, size, true));
            const result: u64 = match (value.op) {
                Add => a.wrappingAdd(b), Subtract => a.wrappingSub(b), Multiply => a.wrappingMul(b), And => a & b, Or => a | b, Xor => a ^ b,
                ShiftLeft => a << (b & (bits - 1)), ShiftRightUnsigned => a >> (b & (bits - 1)),
                ShiftRight => truncate<u64, i64>(signed >> (b & (bits - 1)) as i64),
                _ => { return 0; },
            };
            return self.constant(type, result);
        }
        const isSame = value.a == value.b;
        match (value.op) {
            Add => {
                if (right == null) { return 0; }
                if (right! == 0) { return value.a; }
                if (first.op == Do.Slot) { self.graph.values[id] = Value { ...first, block: value.block, number: first.number.wrappingAdd(right!) }; return 0; }
                if (first.op == Do.Add && self.constantOf(first.b) is Some(inner)) {
                    const sum = self.constant(type, inner.wrappingAdd(right!));
                    self.graph.values[id].a = first.a;
                    self.graph.values[id].b = sum;
                    self.graph.values[id].kind = 0;
                }
            },
            Subtract => {
                if (isSame) { return self.constant(type, 0); }
                if (right != null) {
                    const negative = self.constant(type, (0 as u64).wrappingSub(right!));
                    self.graph.values[id] = Value { ...value, op: Do.Add, b: negative, kind: 0 };
                }
            },
            Multiply => {
                if (right == null) { return 0; }
                if (right! == 0) { return value.b; }
                if (right! == 1) { return value.a; }
                if (right!.isPowerOfTwo()) {
                    const count = self.constant(Type.Short, right!.trailingZeros() as u64);
                    self.graph.values[id] = Value { ...value, op: Do.ShiftLeft, b: count, kind: 0 };
                }
            },
            And => {
                if (isSame) { return value.a; }
                if (right == null) { return 0; }
                if (right! == 0) { return value.b; }
                if (self.partBelow(value.a, 64 - right!.leadingZeros() as u64) is Some(part)) { self.graph.values[id].a = part; return 0; }
                // A mask that keeps every bit that can be set
                if ((right! & right!.wrappingAdd(1)) == 0 && self.limit(value.a, 3) <= right!) { return value.a; }
                if (first.op == Do.And && self.constantOf(first.b) is Some(inner)) {
                    const both = self.constant(type, inner & right!);
                    self.graph.values[id].a = first.a;
                    self.graph.values[id].b = both;
                }
            },
            Or | Xor => {
                if (isSame) { return value.op == Do.Or ? value.a : self.constant(type, 0); }
                if (right == null) { return 0; }
                if (right! == 0) { return value.a; }
                if (value.op == Do.Xor && right! == 1 && first.op == Do.Compare) {
                    self.graph.values[id] = Value { ...first, block: value.block, kind: opposite(conditionFrom(first.kind)) as u8 };
                }
                if (value.op == Do.Xor && first.op == Do.Xor && self.constantOf(first.b) is Some(inner)) {
                    const both = self.constant(type, inner ^ right!);
                    self.graph.values[id].a = first.a;
                    self.graph.values[id].b = both;
                }
            },
            ShiftLeft | ShiftRight | ShiftRightUnsigned => {
                if (left == Some(0)) { return value.a; }
                if (right == null) { return 0; }
                if (right! == 0) { return value.a; }
                if (value.op == Do.ShiftRightUnsigned) {
                    if (self.partAbove(value.a, right!) is Some(part)) { self.graph.values[id].a = part; return 0; }
                    const rest = bits - right!;
                    if (first.op == Do.ShiftLeft && self.constantOf(first.b) == right && (rest == 8 || rest == 16 || rest == 32)) {
                        // Both shifts together only remove the upper bits.
                        self.graph.values[id] = Value { ...value, op: Do.Extend, a: first.a, b: 0, size: (rest / 8) as u8, isSigned: false, kind: 0 };
                        return 0;
                    }
                }
                if (first.op == value.op && self.constantOf(first.b) is Some(inner)) {
                    const sum = inner + right!;
                    if (sum < bits) {
                        const count = self.constant(Type.Short, sum);
                        self.graph.values[id].a = first.a;
                        self.graph.values[id].b = count;
                    } else if (value.op != Do.ShiftRight) {
                        return self.constant(type, 0);
                    }
                }
            },
            _ => {},
        }
        return 0;
    }

    private function foldDivision(self: &mut Simplifier, id: u32, value: Value): u32 {
        const type = value.type;
        const size = bytesOf(type);
        const isDivision = value.op == Do.Divide;
        const divisor = self.constantOf(value.b) ?? return 0;
        if (divisor == 0) { return 0; }
        if (divisor == 1) { return isDivision ? value.a : self.constant(type, 0); }
        const given = self.constantOf(value.a);
        if (given != null) {
            if (!value.isSigned) { return self.constant(type, isDivision ? given! / divisor : given! % divisor); }
            const (a, b) = (truncate<i64, u64>(extended(given!, size, true)), truncate<i64, u64>(extended(divisor, size, true)));
            if (b == -1) { return isDivision ? 0 : self.constant(type, 0); }
            return self.constant(type, truncate<u64, i64>(isDivision ? a / b : a % b));
        }
        if (value.isSigned && self.isNotNegative(value.a, 3) && self.isConstantPositive(divisor, size)) { self.graph.values[id].isSigned = false; return 0; }
        if (!value.isSigned && divisor.isPowerOfTwo()) {
            const other = isDivision ? self.constant(Type.Short, divisor.trailingZeros() as u64) : self.constant(type, divisor - 1);
            self.graph.values[id] = Value { ...value, op: isDivision ? Do.ShiftRightUnsigned : Do.And, b: other };
        }
        return 0;
    }

    private function isConstantPositive(self: &Simplifier, value: u64, size: u64): bool { return truncate<i64, u64>(extended(value, size, true)) > 0; }

    private function foldChecked(self: &mut Simplifier, id: u32, value: Value): u32 {
        const size = value.size as u64;
        const (left, right) = (self.constantOf(value.a), self.constantOf(value.b));
        const plain = match (value.op) { AddChecked => Do.Add, SubtractChecked => Do.Subtract, _ => Do.Multiply };
        if (right == Some(0) && plain != Do.Multiply) { return value.a; }
        if (right == Some(0)) { return value.b; }
        if (right == Some(1) && plain == Do.Multiply) { return value.a; }
        if (value.a == value.b && plain == Do.Subtract) { return self.constant(value.type, 0); }
        if (self.fits(value, plain, size, left, right)) {
            self.graph.values[id] = Value { ...value, op: plain, size: 0, c: 0, number: 0, kind: EXACT };
            return 0;
        }
        const known = self.equal.get(&keyOf(&value));
        if (known != null && self.paths.dominates(self.graph.values[*known!].block, self.block)) { return *known!; }
        if (plain == Do.Multiply && !value.isSigned && size >= 4 && right != null && right!.countOnes() == 1) {
            // A comparison is cheaper than the upper half of a product.
            const shift = right!.trailingZeros() as u64;
            const most = self.constant(value.type, 0xFFFFFFFFFFFFFFFF as u64 >> (64 - size * 8) >> shift);
            const isLarge = self.put(Value { ...NOTHING, op: Do.Compare, type: Type.Short, kind: Condition.Above as u8, size: size as u8, a: value.a, b: most, node: value.node });
            self.put(Value { ...NOTHING, op: Do.TrapIf, a: isLarge, c: value.c, number: self.graph.message("integer overflow"), node: value.node });
            self.graph.values[id] = Value { ...value, op: Do.Multiply, size: 0, c: 0, number: 0, kind: EXACT };
        }
        return 0;
    }

    // Whether a calculation never leaves the range of its type.
    private function fits(self: &Simplifier, value: Value, op: Do, size: u64, left: u64 | null, right: u64 | null): bool {
        const all = 0xFFFFFFFFFFFFFFFF as u64 >> (64 - size * 8);
        const isSmall = value.isSigned ? self.isNotNegative(value.a, 3) && self.isNotNegative(value.b, 3) : true;
        const largest = value.isSigned ? all >> 1 : all;
        const (first, second) = (self.limit(value.a, 4), self.limit(value.b, 4));
        if (value.isSigned && left != null && right != null) {
            const (a, b) = (truncate<i64, u64>(extended(left!, size, true)), truncate<i64, u64>(extended(right!, size, true)));
            if (a < -1000000000 || a > 1000000000 || b < -1000000000 || b > 1000000000) { return false; }
            const result = match (op) { Add => a + b, Subtract => a - b, _ => a * b };
            return result <= truncate<i64, u64>(largest) && result >= -truncate<i64, u64>(largest);
        }
        if (value.isSigned) {
            const (a, b) = (self.reach(value.a, size, 3), self.reach(value.b, size, 3));
            if (a <= largest && b <= largest && (op == Do.Multiply ? b == 0 || a <= largest / b : a <= largest - b)) { return true; }
        }
        match (op) {
            Add => {
                if (isSmall && first <= largest && second <= largest && first <= largest - second) { return true; }
                if (size >= 4 && right == Some(1) && self.has(value.a, value.isSigned ? Fact.Less : Fact.Below)) { return true; }
                // A positive number and a negative one
                return value.isSigned && right != null && size >= 4 && truncate<i64, u64>(extended(right!, size, true)) < 0 && self.isNotNegative(value.a, 3);
            },
            Subtract => {
                if (value.isSigned) {
                    if (isSmall) { return true; }
                    return size >= 4 && right == Some(1) && self.has(value.a, Fact.Greater);
                }
                if (right == Some(1) && self.has(value.a, Fact.Above)) { return true; }
                if (left != null && second <= left!) { return true; }
                const (key, _) = Simplifier.answerKey(Condition.Below, size.max(4) as u8, value.a, value.b);
                if (self.answer(key) == false) { return true; }
                const (other, _) = Simplifier.answerKey(Condition.Below, size.max(4) as u8, value.b, value.a);
                return self.answer(other) == true;
            },
            _ => { return isSmall && first <= largest && second <= largest && (second == 0 || first <= largest / second); },
        }
    }

    // The furthest that a number with a sign can be from zero, or more than any
    // number if nobody knows.
    private function reach(self: &Simplifier, id: u32, size: u64, depth: u32): u64 {
        const value = self.graph.values[id];
        if (depth == 0) { return ANYTHING; }
        const isExact = value.kind == EXACT && value.isSigned;
        return match (value.op) {
            Constant => {
                const number = truncate<i64, u64>(extended(value.number, size, true));
                number < 0 ? (0 as u64).wrappingSub(truncate<u64, i64>(number)) : truncate<u64, i64>(number)
            },
            Extend | Load if ((value.size as u64) < size) => 1 as u64 << (value.size as u64 * 8 - (value.isSigned ? 1 : 0)),
            Add | Subtract if (isExact) => {
                const (a, b) = (self.reach(value.a, size, depth - 1), self.reach(value.b, size, depth - 1));
                a < ANYTHING / 4 && b < ANYTHING / 4 ? a + b : ANYTHING
            },
            Multiply if (isExact) => {
                const (a, b) = (self.reach(value.a, size, depth - 1), self.reach(value.b, size, depth - 1));
                a < 1 << 31 && b < 1 << 31 ? a * b : ANYTHING
            },
            _ => ANYTHING,
        };
    }

    // The side of `high << 32 | low` that decides the lower bits.
    private function partBelow(self: &Simplifier, id: u32, bits: u64): u32 | null {
        const value = self.graph.values[id];
        if (value.op != Do.Or) { return null; }
        const isAbove = (other: u32): bool => {
            const own = self.graph.values[other];
            return own.op == Do.ShiftLeft && self.constantOf(own.b) is Some(count) && count >= bits && count < bytesOf(own.type) * 8;
        };
        return isAbove(value.a) ? Some(value.b) : isAbove(value.b) ? Some(value.a) : null;
    }

    // The side of `high << 32 | low` that is left after a shift to the right.
    private function partAbove(self: &Simplifier, id: u32, bits: u64): u32 | null {
        const value = self.graph.values[id];
        if (value.op != Do.Or) { return null; }
        return self.limit(value.b, 2) >> bits == 0 ? Some(value.a) : self.limit(value.a, 2) >> bits == 0 ? Some(value.b) : null;
    }

    private function foldExtend(self: &mut Simplifier, id: u32, value: Value): u32 {
        const inner = self.graph.values[value.a];
        if (inner.op == Do.Constant) { return self.constant(value.type, extended(inner.number, value.size as u64, value.isSigned)); }
        if (value.size == 8) { return value.a; }
        if (inner.type == value.type && self.isExtended(value.a, value.size, value.isSigned, 2)) { return value.a; }
        if (inner.op == Do.Narrow && value.size <= 4) { self.graph.values[id].a = inner.a; return 0; }
        if (self.partBelow(value.a, value.size as u64 * 8) is Some(part)) { self.graph.values[id].a = part; return 0; }
        if (inner.op != Do.Extend) {
            // The sign does not matter if it is never set.
            if (value.type == Type.Long && value.size == 4 && value.isSigned && inner.type == Type.Short && self.isNotNegative(value.a, 3)) {
                self.graph.values[id].isSigned = false;
            }
            return 0;
        }
        if (value.size <= inner.size) { self.graph.values[id].a = inner.a; return 0; }
        if (inner.isSigned == value.isSigned || !inner.isSigned) {
            self.graph.values[id].a = inner.a;
            self.graph.values[id].size = inner.size;
            self.graph.values[id].isSigned = inner.isSigned;
        }
        return 0;
    }

    private function foldNarrow(self: &mut Simplifier, id: u32, value: Value): u32 {
        const choice = self.graph.values[value.a];
        if (choice.op == Do.Phi && choice.block == self.block) {
            // Choose between the halves if they are there already.
            let items = Vector<u32>.new();
            for (const n of 0..self.graph.lists[choice.list].length) {
                const item = self.graph.values[renamed(&self.map, self.graph.lists[choice.list][n])];
                const isHalf = item.op == Do.Extend && item.size == 4 && self.graph.values[item.a].type == Type.Short;
                if (!isHalf && item.op != Do.Constant) { break; }
                const own = isHalf ? item.a : self.constant(Type.Short, item.number);
                items.push(own);
            }
            if (items.length == self.graph.lists[choice.list].length) {
                const list = self.graph.addList(items);
                const own = self.graph.create(Value { ...NOTHING, op: Do.Phi, type: Type.Short, list: list, block: self.block });
                self.code.insert(0, own);
                return own;
            }
        }
        const inner = self.graph.values[value.a];
        match (inner.op) {
            Constant => { return self.constant(Type.Short, inner.number); },
            Or => { if (self.partBelow(value.a, 32) is Some(part)) { self.graph.values[id].a = part; } },
            Extend => {
                const from = self.graph.values[inner.a];
                if (inner.size == 4) {
                    if (from.type == Type.Short) { return inner.a; }
                    self.graph.values[id].a = inner.a;
                } else {
                    self.graph.values[id] = Value { ...inner, type: Type.Short, block: value.block };
                }
            },
            _ => {},
        }
        return 0;
    }

    private function answered(self: &mut Simplifier, id: u32): u32 {
        const known = self.answer((ALWAYS, id as u64)) ?? return 0;
        return self.constant(Type.Short, known ? 1 : 0);
    }

    private function exchange(self: &mut Simplifier, id: u32, value: Value): void {
        self.graph.values[id] = Value { ...value, a: value.b, b: value.a, kind: mirrored(conditionFrom(value.kind)) as u8 };
    }

    private function foldCompare(self: &mut Simplifier, id: u32, value: Value): u32 {
        const condition = conditionFrom(value.kind);
        const size = value.size as u64;
        const (left, right) = (self.constantOf(value.a), self.constantOf(value.b));
        const all = 0xFFFFFFFFFFFFFFFF as u64 >> (64 - size * 8);
        const top = all >> 1;
        if (left != null && right != null) { return self.constant(Type.Short, holds(condition, left!, right!, size) ? 1 : 0); }
        if (value.a == value.b) { return self.constant(Type.Short, holds(condition, 0, 0, size) ? 1 : 0); }
        if (left != null) { self.exchange(id, value); return 0; }
        if (right == null) {
            // These have a smaller side first.
            if (condition == Condition.Above || condition == Condition.Greater || condition == Condition.BelowEqual || condition == Condition.LessEqual) { self.exchange(id, value); return 0; }
            if ((condition == Condition.Equal || condition == Condition.NotEqual) && value.a > value.b) { self.exchange(id, value); return 0; }
        } else {
            const number = extended(right!, size, false);
            // Only "less" and its opposite are left afterwards.
            const isLast = match (condition) { Above | BelowEqual => number == all, Greater | LessEqual => number == top, _ => false };
            const next = match (condition) {
                Above => Condition.AboveEqual, BelowEqual => Condition.Below, Greater => Condition.GreaterEqual, LessEqual => Condition.Less, _ => condition,
            };
            if (next != condition) {
                if (isLast) { return self.constant(Type.Short, condition == Condition.BelowEqual || condition == Condition.LessEqual ? 1 : 0); }
                const more = self.constant(self.graph.values[value.b].type, number.wrappingAdd(1));
                self.graph.values[id].b = more;
                self.graph.values[id].kind = next as u8;
                return 0;
            }
            const most = self.limit(value.a, 4);
            const isBelow = condition == Condition.Below || condition == Condition.AboveEqual || (condition == Condition.Less || condition == Condition.GreaterEqual) && number <= top && most <= top;
            if (isBelow && most < number) { return self.constant(Type.Short, condition == Condition.Below || condition == Condition.Less ? 1 : 0); }
            if (isBelow && number == 0) { return self.constant(Type.Short, condition == Condition.Below || condition == Condition.Less ? 0 : 1); }
            const isOrder = condition == Condition.Less || condition == Condition.GreaterEqual;
            if (number == 1 && (condition == Condition.Below || condition == Condition.AboveEqual || isOrder && self.isNotNegative(value.a, 3))) {
                const zero = self.constant(self.graph.values[value.b].type, 0);
                self.graph.values[id].b = zero;
                self.graph.values[id].kind = (condition == Condition.Below || condition == Condition.Less ? Condition.Equal : Condition.NotEqual) as u8;
                return 0;
            }
            if (number == 0) {
                if ((condition == Condition.Less || condition == Condition.GreaterEqual) && self.isNotNegative(value.a, 3)) {
                    return self.constant(Type.Short, condition == Condition.Less ? 0 : 1);
                }
                const isTest = condition == Condition.Equal || condition == Condition.NotEqual;
                if (isTest && self.has(value.a, Fact.NotZero)) { return self.constant(Type.Short, condition == Condition.Equal ? 0 : 1); }
                if (isTest && size == 4 && self.isTruth(value.a, 4)) {
                    if (condition == Condition.NotEqual) { return value.a; }
                    const inner = self.graph.values[value.a];
                    if (inner.op == Do.Compare) {
                        self.graph.values[id] = Value { ...inner, block: value.block, kind: opposite(conditionFrom(inner.kind)) as u8 };
                        return 0;
                    }
                }
                const inner = self.graph.values[value.a];
                // References of slots and functions are never null.
                if (isTest && size == 8 && (inner.op == Do.Slot || inner.op == Do.Address && inner.kind == 0)) { return self.constant(Type.Short, condition == Condition.Equal ? 0 : 1); }
            }
            if (number == 1 && size == 4 && (condition == Condition.Equal || condition == Condition.NotEqual) && self.isTruth(value.a, 4)) {
                const zero = self.constant(Type.Short, 0);
                self.graph.values[id].b = zero;
                self.graph.values[id].kind = opposite(condition) as u8;
                return 0;
            }
        }
        if (self.graph.values[value.a].op == Do.Choose && right != null) {
            const chosen = self.compareChoice(id, value, right!);
            if (chosen != 0) { return chosen; }
        }
        if (self.shorten(id, value, size, right)) { return 0; }
        const (key, isNegated) = Simplifier.answerKey(condition, value.size, value.a, value.b);
        const known = self.answer(key);
        if (known != null) { return self.constant(Type.Short, known! != isNegated ? 1 : 0); }
        if (condition == Condition.Equal || condition == Condition.NotEqual) {
            // One side is smaller than the other one.
            for (const order of [Condition.Below, Condition.Less]) {
                for (const (a, b) of [(value.a, value.b), (value.b, value.a)]) {
                    const (other, _) = Simplifier.answerKey(*order, value.size, *a, *b);
                    if (self.answer(other) == true) { return self.constant(Type.Short, condition == Condition.Equal ? 0 : 1); }
                }
            }
        }
        if (right != null) {
            const answer = answerAt(&*self.graph, self.paths, &self.map, self.block, Question { condition: condition, size: value.size, a: value.a, b: value.b });
            if (answer != null) { return self.constant(Type.Short, answer! ? 1 : 0); }
        }
        return 0;
    }

    // Compare the shorter numbers that two others come from.
    private function shorten(self: &mut Simplifier, id: u32, value: Value, size: u64, right: u64 | null): bool {
        const left = self.graph.values[value.a];
        if (size != 8 || left.op != Do.Extend || left.size != 4 || self.graph.values[left.a].type != Type.Short) { return false; }
        const condition = conditionFrom(value.kind);
        const isSign = condition == Condition.Less || condition == Condition.GreaterEqual;
        // Numbers without a sign that grew have none either.
        const shorter = isSign && !left.isSigned ? (condition == Condition.Less ? Condition.Below : Condition.AboveEqual) : condition;
        let other: u32 = 0;
        if (right != null) {
            if (extended(right!, 4, left.isSigned) != right!) { return false; }
            other = self.constant(Type.Short, right!);
        } else {
            const second = self.graph.values[value.b];
            if (second.op != Do.Extend || second.size != 4 || second.isSigned != left.isSigned || self.graph.values[second.a].type != Type.Short) { return false; }
            other = second.a;
        }
        self.graph.values[id] = Value { ...value, a: left.a, b: other, size: 4, kind: shorter as u8 };
        return true;
    }

    // Compare both values of a choice instead. The result is 0 if that does not
    // help.
    private function compareChoice(self: &mut Simplifier, id: u32, value: Value, number: u64): u32 {
        const choice = self.graph.values[value.a];
        if (self.compareOrder(id, value, choice, number)) { return 0; }
        const yes = self.compareWith(value, choice.b, number) ?? return 0;
        const no = self.compareWith(value, choice.c, number) ?? return 0;
        if (yes == no) { return self.constant(Type.Short, yes ? 1 : 0); }
        if (yes && self.isTruth(choice.a, 4)) { return choice.a; }
        const size: u8 = self.graph.values[choice.a].type == Type.Long ? 8 : 4;
        const zero = self.constant(self.graph.values[choice.a].type, 0);
        self.graph.values[id] = Value { ...value, a: choice.a, b: zero, size: size, isSigned: false, kind: (yes ? Condition.NotEqual : Condition.Equal) as u8 };
        return 0;
    }

    // The test of an order such as `left.compare(right) <= 0` needs one
    // comparison, although the order comes from two: -1 if `x < y`, and
    // otherwise whether `y < x`.
    private function compareOrder(self: &mut Simplifier, id: u32, value: Value, choice: Value, number: u64): bool {
        const (less, more) = (self.graph.values[choice.a], self.graph.values[choice.c]);
        const kind = conditionFrom(less.kind);
        const isOrder = less.op == Do.Compare && more.op == Do.Compare && less.kind == more.kind && less.size == more.size
            && (kind == Condition.Less || kind == Condition.Below)
            && renamed(&self.map, less.a) == renamed(&self.map, more.b) && renamed(&self.map, less.b) == renamed(&self.map, more.a);
        if (!isOrder) { return false; }
        const ifLess = self.compareWith(value, choice.b, number) ?? return false;
        const (condition, size) = (conditionFrom(value.kind), value.size as u64);
        const (ifSame, ifMore) = (holds(condition, 0, number, size), holds(condition, 1, number, size));
        if (ifSame == ifMore) { return false; }
        const answer = ifLess != ifSame ? (ifLess ? Condition.NotEqual : Condition.Equal) : ifMore ? kind : opposite(kind);
        self.graph.values[id] = Value { ...more, block: value.block, kind: answer as u8 };
        return true;
    }

    // What a comparison with a constant says about a value, if it is known.
    private function compareWith(self: &Simplifier, compare: Value, id: u32, number: u64): bool | null {
        const (condition, size) = (conditionFrom(compare.kind), compare.size as u64);
        if (self.constantOf(id) is Some(known)) { return Some(holds(condition, known, number, size)); }
        if (!self.isTruth(id, 4)) { return null; }
        const answer = holds(condition, 0, number, size);
        return holds(condition, 1, number, size) == answer ? Some(answer) : null;
    }

    private function foldChoose(self: &mut Simplifier, id: u32, value: Value): u32 {
        const test = self.tested(value.a);
        if (self.constantOf(test) is Some(number)) { return number == 0 ? value.c : value.b; }
        if (value.b == value.c) { return value.b; }
        if (value.type == Type.Short && self.isTruth(test, 4) && self.isConstant(value.b, 1) && self.isConstant(value.c, 0)) { return test; }
        if (value.type == Type.Short && self.isTruth(test, 4) && self.isConstant(value.b, 0) && self.isConstant(value.c, 1)) {
            const zero = self.constant(Type.Short, 0);
            self.graph.values[id] = Value { ...value, op: Do.Compare, kind: Condition.Equal as u8, size: 4, a: test, b: zero, c: 0 };
            return 0;
        }
        const inner = self.graph.values[test];
        // Exchange the sides instead of inverting the test.
        if (inner.op == Do.Compare && conditionFrom(inner.kind) == Condition.Equal && inner.size == 4 && self.isConstant(inner.b, 0) && self.isTruth(inner.a, 4)) {
            self.graph.values[id] = Value { ...value, a: inner.a, b: value.c, c: value.b };
            return 0;
        }
        self.graph.values[id].a = test;
        return 0;
    }

    private function foldPhi(self: &mut Simplifier, id: u32, value: Value): u32 {
        let same: u32 = 0;
        for (const item of &self.graph.lists[value.list]) {
            const other = renamed(&self.map, *item);
            if (other == id || other == same) { continue; }
            if (same != 0) { return self.samePhi(id, value); }
            same = other;
        }
        return same == 0 ? self.constant(value.type, 0) : same;
    }

    // Another choice in this block between the same values.
    private function samePhi(self: &Simplifier, id: u32, value: Value): u32 {
        const list = &self.graph.lists[value.list];
        for (const other of &self.code) {
            const item = self.graph.values[*other];
            if (item.op != Do.Phi) { continue; }
            if (item.type == value.type && self.graph.lists[item.list].iterate().zip(list.iterate()).every((pair) => {
                const (a, b) = (renamed(&self.map, *pair.0), renamed(&self.map, *pair.1));
                return a == b || a == *other && b == id;
            })) { return *other; }
        }
        return 0;
    }

    private function floatOf(self: &Simplifier, id: u32): f64 | null {
        const value = self.graph.values[id];
        if (value.op != Do.Float) { return null; }
        return value.type == Type.Single ? unsafe { bitCast<u32, f32>(value.number as u32) } as f64 : unsafe { bitCast<u64, f64>(value.number) };
    }

    private function floatConstant(self: &mut Simplifier, type: Type, value: f64): u32 {
        const bits = type == Type.Single ? unsafe { bitCast<f32, u32>(value as f32) } as u64 : unsafe { bitCast<f64, u64>(value) };
        return self.put(Value { ...NOTHING, op: Do.Float, type: type, number: bits });
    }

    private function foldFloat(self: &mut Simplifier, id: u32, value: Value): u32 {
        const first = self.graph.values[value.a];
        match (value.op) {
            FromBits => {
                if (first.op == Do.Constant) { return self.put(Value { ...NOTHING, op: Do.Float, type: value.type, number: first.number }); }
                if (first.op == Do.ToBits && self.graph.values[first.a].type == value.type) { return first.a; }
            },
            ToBits => {
                if (first.op == Do.Float) { return self.constant(value.type, first.number); }
                if (first.op == Do.FromBits && self.graph.values[first.a].type == value.type) { return first.a; }
            },
            FromInteger => {
                const number = self.constantOf(value.a) ?? return 0;
                const whole = extended(number, value.size as u64, value.isSigned);
                // Larger numbers would be rounded twice.
                if (value.isSigned) {
                    const signed = truncate<i64, u64>(whole);
                    if (signed > -(1 << 52) && signed < 1 << 52) { return self.floatConstant(value.type, signed as f64); }
                } else if (whole < 1 << 52) {
                    return self.floatConstant(value.type, whole as f64);
                }
            },
            Convert => {
                const known = self.floatOf(value.a);
                if (known != null) { return self.floatConstant(value.type, known!); }
                // A root of a short float that was only widened for it
                if (value.type == Type.Single && (first.op == Do.Root || first.op == Do.Absolute)) {
                    const inner = self.graph.values[first.a];
                    if (inner.op == Do.Convert && self.graph.values[inner.a].type == Type.Single) {
                        self.graph.values[id] = Value { ...first, type: Type.Single, a: inner.a, block: value.block };
                    }
                }
            },
            FloatNegate => { if (self.floatOf(value.a) is Some(known)) { return self.floatConstant(value.type, -known); } },
            _ => {
                const (left, right) = (self.floatOf(value.a), self.floatOf(value.b));
                if (left == null || right == null || value.type != Type.Double) { return 0; }
                const (a, b) = (left!, right!);
                return self.floatConstant(Type.Double, match (value.op) { FloatAdd => a + b, FloatSubtract => a - b, FloatMultiply => a * b, _ => a / b });
            },
        }
        return 0;
    }

    // Memory

    private function baseOf(self: &Simplifier, id: u32): (u64, u64) {
        const value = self.graph.values[id];
        return value.op == Do.Slot ? (SLOT | value.a as u64, value.number) : (id as u64, 0);
    }

    private function foldAccess(self: &mut Simplifier, id: u32, value: Value): u32 {
        const base = self.graph.values[value.a];
        if (base.op == Do.Add && self.constantOf(base.b) is Some(distance) && distance < 1 << 20 && value.number < 1 << 20) {
            self.graph.values[id].a = base.a;
            self.graph.values[id].number = value.number + distance;
            return 0;
        }
        if (value.isVolatile) { return 0; }
        const (key, start) = self.baseOf(value.a);
        const offset = start.wrappingAdd(value.number);
        if (value.op == Do.Store) {
            // Writing what is there already changes nothing.
            if (self.memory.iterate().some((item) => item.base == key && item.offset == offset && item.size == value.size && item.value == value.b)) { self.graph.values[id].op = Do.Nothing; }
            return 0;
        }
        if (base.op == Do.Address && base.number >> 32 == Symbol.Table as u64 && value.size == 8 && value.number % 8 == 0) {
            const method = self.compiler.tables[(base.number & 0xFFFFFFFF) as u32].methods[value.number as usize / 8];
            if (method != NO_METHOD) {
                const kind = self.compiler.isTracked(method) ? Symbol.Receiver : Symbol.Function;
                return self.put(Value { ...NOTHING, op: Do.Address, type: Type.Long, number: symbolKey(kind, method) });
            }
        }
        for (const n of 0..self.memory.length) {
            const item = self.memory[n];
            if (item.base != key || item.offset != offset || item.size != value.size) { continue; }
            return self.reused(id, value, item.value);
        }
        if (self.isFresh && value.b == 0) {
            const choice = self.choiceOf(key, offset, value);
            if (choice != 0) {
                self.note(Known { base: key, offset: offset, size: value.size, isSigned: false, value: choice });
                return self.reused(id, value, choice);
            }
        }
        return 0;
    }

    // A choice between what memory holds on each way to this block. The address
    // may depend on the way, as it does after a search that can end in several
    // places.
    private function choiceOf(self: &mut Simplifier, key: u64, offset: u64, value: Value): u32 {
        const length = self.graph.blocks[self.block].from.length;
        let items = Vector<u32>.new();
        let type = Type.None;
        for (const n of 0..length) {
            const from = self.graph.blocks[self.block].from[n];
            let (base, place) = (key, offset);
            if ((key & SLOT) == 0) {
                const other = self.onWay(key as u32, n, from, 3);
                if (other == 0) { return 0; }
                const address = self.graph.values[other];
                const (start, more) = self.baseOf(other);
                base = start;
                place = offset.wrappingAdd(more);
                if (address.op == Do.Add && self.constantOf(address.b) is Some(distance) && distance < 1 << 20) {
                    base = address.a as u64;
                    place = offset + distance;
                }
            }
            const found = self.states[from].iterate().find((item) => item.base == base && item.offset == place && item.size == value.size) ?? return 0;
            const own = self.graph.values[found.value].type;
            if (type != Type.None && own != type || value.size == 8 && own != value.type) { return 0; }
            type = own;
            items.push(found.value);
        }
        if (items.iterate().every((item) => *item == items[0])) { return items[0]; }
        const list = self.graph.addList(items);
        const id = self.graph.create(Value { ...NOTHING, op: Do.Phi, type: type, list: list, block: self.block });
        self.code.insert(0, id);
        return id;
    }

    // What a value of this block was at the end of a block before it.
    private function onWay(self: &Simplifier, id: u32, way: usize, from: u32, depth: u32): u32 {
        const value = self.graph.values[id];
        if (value.block != self.block || isFixed(value.op)) { return id; }
        if (value.op == Do.Phi) { return renamed(&self.map, self.graph.lists[value.list][way]); }
        if (depth == 0 || !isPure(value.op) || value.list != 0) { return 0; }
        const a = self.onWay(value.a, way, from, depth - 1);
        const b = value.b == 0 ? 0 : self.onWay(value.b, way, from, depth - 1);
        const c = value.c == 0 ? 0 : self.onWay(value.c, way, from, depth - 1);
        if (a == 0 || b == 0 && value.b != 0 || c == 0 && value.c != 0) { return 0; }
        const known = self.equal.get(&keyOf(&Value { ...value, a: a, b: b, c: c })) ?? return 0;
        return self.paths.dominates(self.graph.values[*known].block, from) ? *known : 0;
    }

    // Use a value that memory holds in place of loading it.
    private function reused(self: &mut Simplifier, id: u32, value: Value, known: u32): u32 {
        const from = self.graph.values[known].type;
        if (isFloat(from) != isFloat(value.type)) {
            if (bytesOf(from) != bytesOf(value.type) || value.size as u64 != bytesOf(from)) { return 0; }
            self.graph.values[id] = Value { ...NOTHING, op: isFloat(value.type) ? Do.FromBits : Do.ToBits, type: value.type, a: known, block: value.block };
            return 0;
        }
        if (isFloat(from)) { return from == value.type ? known : 0; }
        if (value.size == 8) { return from == Type.Long ? known : 0; }
        if (value.size == 4 && value.type == Type.Short) {
            if (from == Type.Short) { return known; }
            self.graph.values[id] = Value { ...NOTHING, op: Do.Narrow, type: Type.Short, a: known, block: value.block };
            return 0;
        }
        self.graph.values[id] = Value { ...NOTHING, op: Do.Extend, type: value.type, size: value.size, isSigned: value.isSigned, a: known, block: value.block };
        return 0;
    }

    private function isPrivate(self: &Simplifier, base: u64): bool { return (base & SLOT) != 0 && !self.isShared[(base & 0xFFFFFFFF) as u32]; }

    // Forget what a write to memory may change.
    private function forget(self: &mut Simplifier, base: u64, offset: u64, size: u64): void {
        let kept = Vector<Known>.withCapacity(self.memory.length);
        for (const item of &self.memory) {
            const isApart = item.base == base ? item.offset + item.size as u64 <= offset || offset + size <= item.offset
                : (item.base & SLOT) != 0 && (base & SLOT) != 0 || self.isPrivate(item.base) || self.isPrivate(base);
            if (isApart) { kept.push(*item); }
        }
        self.memory = kept;
    }

    private function note(self: &mut Simplifier, known: Known): void {
        if (self.memory.length >= MOST_KNOWN) { self.memory.removeAt(0); }
        self.memory.push(known);
    }

    // An earlier comparison of the same text, which nobody wrote to since.
    private function sameComparison(self: &Simplifier, value: Value): u32 {
        const list = &self.graph.lists[value.list];
        for (const item of &self.memory) {
            if (item.base != COMPARED) { continue; }
            const other = self.graph.values[item.value];
            if (other.number == value.number && self.graph.lists[other.list] == *list) { return item.value; }
        }
        return 0;
    }

    private function access(self: &mut Simplifier, id: u32): void {
        const value = self.graph.values[id];
        if (value.op != Do.Load) { self.isFresh = false; }
        if (isComparison(value)) {
            self.note(Known { base: COMPARED, offset: 0, size: 0, isSigned: false, value: id });
            return;
        }
        if (isCall(value.op) || value.op == Do.Atomic || value.op == Do.Fence || value.isVolatile) {
            const shared = &self.isShared;
            self.memory.retain((item) => (item.base & SLOT) != 0 && !shared[(item.base & 0xFFFFFFFF) as u32]);
            return;
        }
        const (base, start) = self.baseOf(value.a);
        match (value.op) {
            Load => { self.note(Known { base: base, offset: start.wrappingAdd(value.number), size: value.size, isSigned: value.isSigned, value: id }); },
            Store => {
                const offset = start.wrappingAdd(value.number);
                self.forget(base, offset, value.size as u64);
                self.note(Known { base: base, offset: offset, size: value.size, isSigned: false, value: value.b });
            },
            Clear => { self.forget(base, start, value.number); },
            _ => {
                // The copy holds what the original holds.
                const (from, first) = self.baseOf(value.b);
                let copied = Vector<Known>.new();
                for (const item of &self.memory) {
                    if (item.base != from || item.offset < first || item.offset + item.size as u64 > first + value.number) { continue; }
                    copied.push(Known { ...*item, base: base, offset: item.offset - first + start });
                }
                self.forget(base, start, value.number);
                for (const item of &copied) { self.note(*item); }
            },
        }
    }
}

// Marks a sum that nobody had to check, because it always fits its type.
export const EXACT: u8 = 1;

const ANYTHING: u64 = 0xFFFFFFFFFFFFFFFF;
// A key for the answers of values that are no comparison.
const ALWAYS: u64 = 0xFFFFFFFFFFFFFFFF;

// Whether a call only reads two texts and compares them.
function isComparison(value: Value): bool {
    return value.op == Do.Call && (value.number == symbolKey(Symbol.Helper, Helper.TextEqual as u32) || value.number == symbolKey(Symbol.Helper, Helper.TextCompare as u32));
}

// Equal keys mean equal results.
function keyOf(value: &Value): (u64, u64, u64) {
    const kind: u64 = value.op == Do.Add || value.op == Do.Subtract || value.op == Do.Multiply ? 0 : value.kind as u64;
    const isSigned: u64 = value.isSigned && kind == value.kind as u64 && !(value.op == Do.Add || value.op == Do.Subtract || value.op == Do.Multiply) ? 1 : 0;
    const size: u64 = value.size as u64;
    return (
        value.op as u64 | value.type as u64 << 8 | kind << 16 | size << 24 | isSigned << 31 | value.c as u64 << 32, value.a as u64 | value.b as u64 << 32, value.number,
    );
}

// Whether a difference of numbers without a sign never goes below zero.
function isExactDifference(value: Value): bool {
    return !value.isSigned && (value.op == Do.SubtractChecked || value.op == Do.Subtract && value.kind == EXACT);
}
