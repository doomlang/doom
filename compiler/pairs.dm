// Computes two floats at once where a program does the same with both.
//
// Points, colors, and matrices have fields that are next to each other, and
// `x`, `y`, and `z` mostly go through the same steps. Two fields fit into a
// vector, so one instruction can do the work of two.
import { Do, Graph, hasFirst, isPure, NOTHING, Type, Value } from "./graph.dm";
import { LaneWork } from "./machine.dm";
import { replace } from "std/memory";
import { Set } from "std/set";

const DEEPEST: u32 = 12;
// Values to look at until two of them count as dependent.
const FARTHEST: usize = 200;
// Instructions that all pairs of a block have to save together. One of them may
// cost some, because others often need the same vectors.
const LEAST: i32 = 3;
const MOST_LOST: i32 = 2;

enum Kind implements Equal {
    // A vector that exists already
    Known,
    // The same operation with both
    Work,
    // Two floats that are next to each other in memory
    Load,
    // The same float twice
    Spread,
    // Two others
    Join,
}

// Two values that may become one vector.
struct Pair {
    kind: Kind;
    first: u32;
    second: u32;
    // The pairs with their operands, or the vector that exists.
    left: u32;
    right: u32;
}

// The place of a number in a vector.
struct Lane { vector: u32; place: u8; }

// Something that changed, in case that the block cannot be put in order.
enum Change { Number(id: u32, value: Value), List(id: u32, list: Vector<u32>) }

struct Pairer {
    graph: &mut Graph;
    block: u32;
    code: Vector<u32>;
    // Where each value is in the code, from 1.
    places: Vector<u32>;
    // How many writes, calls, and checks come before each place.
    times: Vector<u32>;
    users: Vector<Vector<u32>>;
    // Values that other blocks or choices use.
    isOuter: Vector<bool>;
    known: Map<u64, u32>;
    lanes: Map<u32, Lane>;
    plan: Vector<Pair>;
    // The vector for the second of two writes, and the one that comes first in
    // memory. The first write has zeros.
    writes: Map<u32, (u32, u32)>;
    sums: Map<u32, u32>;
    // While the block gets a new order
    isDone: Vector<bool>;
    isOpen: Vector<bool>;
    taken: Map<u32, u32>;
    out: Vector<u32>;
    now: u32;
    changes: Vector<Change>;
}

// Returns whether anything changed. What nobody needs any more stays.
export function joinPairs(graph: &mut Graph): bool {
    let isChanged = false;
    let isOuter = Vector<bool>.new();
    for (const block of 0..graph.blocks.length as u32) {
        if (!hasSeeds(graph, block)) { continue; }
        if (isOuter.isEmpty()) { isOuter = outerValues(graph); }
        isOuter.resize(graph.values.length, false);
        let work = Pairer {
            graph: graph, block: block, code: graph.blocks[block].code.clone(), places: Vector.filled(0 as u32, graph.values.length), times: Vector.new(),
            users: Vector.new(), isOuter: replace(&mut isOuter, Vector.new()), known: Map.new(), lanes: Map.new(), plan: Vector.new(), writes: Map.new(), sums: Map.new(),
            isDone: Vector.new(), isOpen: Vector.new(), taken: Map.new(), out: Vector.new(), now: 0, changes: Vector.new(),
        };
        if (work.run()) { isChanged = true; }
        isOuter = work.isOuter;
    }
    return isChanged;
}

function isPlain(type: Type): bool { return type == Type.Double || type == Type.Single; }

// Whether a block writes two floats next to each other, or adds two products.
function hasSeeds(graph: &Graph, block: u32): bool {
    let writes: usize = 0;
    for (const id of &graph.blocks[block].code) {
        const value = graph.values[*id];
        if (value.op == Do.Store && isPlain(graph.values[value.b].type)) { writes += 1; }
        if (writes > 1 || isProductSum(graph, value)) { return true; }
    }
    return false;
}

function isProductSum(graph: &Graph, value: Value): bool { return value.op == Do.FloatAdd && graph.values[value.a].op == Do.FloatMultiply && graph.values[value.b].op == Do.FloatMultiply; }

function outerValues(graph: &Graph): Vector<bool> {
    let out = Vector.filled(false, graph.values.length);
    let inputs = Vector<u32>.new();
    for (const block of 0..graph.blocks.length as u32) {
        const own = &graph.blocks[block];
        for (const id of &own.code) {
            graph.inputs(*id, &mut inputs);
            const isPhi = graph.values[*id].op == Do.Phi;
            for (const other of &inputs) { if (isPhi || graph.values[*other].block != block) { out[*other] = true; } }
        }
        out[own.test] = true;
        for (let n: usize = 1; n < graph.lists[own.list].length; n += 2) { out[graph.lists[own.list][n]] = true; }
    }
    return out;
}

function workOf(op: Do): LaneWork | null {
    return match (op) { FloatAdd => LaneWork.FloatAdd, FloatSubtract => LaneWork.FloatSubtract, FloatMultiply => LaneWork.FloatMultiply, FloatDivide => LaneWork.FloatDivide, _ => null };
}

// Whether something has to stay where it is, compared with others like it.
function isAnchored(op: Do): bool { return !isPure(op) && op != Do.Load && op != Do.Phi && op != Do.Parameter && op != Do.Result; }

function keyOf(first: u32, second: u32): u64 { return first as u64 << 32 | second as u64; }

extend Pairer {
    private function run(self: &mut Pairer): bool {
        let time: u32 = 0;
        for (const _ of 0..self.graph.values.length) { self.users.push(Vector.new()); }
        let inputs = Vector<u32>.new();
        for (const n of 0..self.code.length) {
            const id = self.code[n];
            self.places[id] = n as u32 + 1;
            self.times.push(time);
            if (isAnchored(self.graph.values[id].op)) { time += 1; }
            self.graph.inputs(id, &mut inputs);
            for (const other of &inputs) { self.users[*other].push(id); }
        }
        // Sums of products come first, because they need the same numbers that
        // others compute with.
        for (const n of 0..self.code.length) { self.addSum(self.code[n]); }
        for (const n of 0..self.code.length) { self.addWrites(n); }
        if (self.known.isEmpty() || self.saved() < LEAST) { return false; }
        if (self.order()) { return true; }
        while (self.changes.pop() is Some(change)) {
            match (change) { Number(id, value) => { self.graph.values[id] = value; }, List(id, list) => { self.graph.lists[id] = list; } }
        }
        return false;
    }

    private function isHere(self: &Pairer, id: u32): bool { return self.places[id] != 0; }

    // `x * x + y * y` adds both numbers of a vector.
    private function addSum(self: &mut Pairer, id: u32): void {
        const value = self.graph.values[id];
        if (!isProductSum(self.graph, value) || !isPlain(value.type)) { return; }
        self.plan.clear();
        const root = self.planFor(value.a, value.b, DEEPEST);
        if (self.plan[root].kind != Kind.Work || self.savings(id, id) < -MOST_LOST) { return; }
        const vector = self.accept(root);
        self.sums.set(id, vector);
    }

    // Two floats that go to places next to each other.
    private function addWrites(self: &mut Pairer, at: usize): void {
        const second = self.code[at];
        const value = self.graph.values[second];
        if (value.op != Do.Store || value.isVolatile || self.writes.has(&second) || !isPlain(self.graph.values[value.b].type)) { return; }
        const size = value.size as u64;
        // Look back for the other one.
        let n = at;
        while (n > 0 && at - n < FARTHEST) {
            n -= 1;
            const id = self.code[n];
            const other = self.graph.values[id];
            if (other.op == Do.Store && !other.isVolatile && other.size == value.size && !self.writes.has(&id) && self.graph.values[other.b].type == self.graph.values[value.b].type) {
                const isBefore = self.isNext(other, value, size);
                if (isBefore || self.isNext(value, other, size)) {
                    const (low, high) = isBefore ? (other, value) : (value, other);
                    self.plan.clear();
                    const root = self.planFor(low.b, high.b, DEEPEST);
                    if (self.savings(id, second) + 1 < -MOST_LOST) { return; }
                    const vector = self.accept(root);
                    self.writes.set(id, (0, 0));
                    self.writes.set(second, (vector, isBefore ? id : second));
                    return;
                }
            }
            if (isAnchored(other.op) || other.op == Do.Load) {
                // The earlier write moves past this.
                if (other.op != Do.Store && other.op != Do.Load || other.isVolatile || !self.isApart(other, value, size)) { return; }
            }
        }
    }

    // What an address counts from, and how far it is from there.
    private function placeOf(self: &Pairer, value: Value): (u64, u64) {
        const base = self.graph.values[value.a];
        return base.op == Do.Slot ? (1 << 32 | base.a as u64, base.number.wrappingAdd(value.number)) : (value.a as u64, value.number);
    }

    private function indexOf(self: &Pairer, value: Value): (u32, u8) { return value.op == Do.Load ? (value.b, value.kind) : (value.c, value.kind); }

    private function isNext(self: &Pairer, low: Value, high: Value, size: u64): bool {
        const ((base, first), (other, second)) = (self.placeOf(low), self.placeOf(high));
        const (index, otherIndex) = (self.indexOf(low), self.indexOf(high));
        return base == other && first.wrappingAdd(size) == second && index.0 == otherIndex.0 && (index.0 == 0 || index.1 == otherIndex.1);
    }

    // Whether an access has nothing to do with the places around a write.
    private function isApart(self: &Pairer, access: Value, write: Value, size: u64): bool {
        const ((base, first), (other, second)) = (self.placeOf(access), self.placeOf(write));
        const (index, otherIndex) = (self.indexOf(access), self.indexOf(write));
        if (base != other || index.0 != otherIndex.0 || index.0 != 0 && index.1 != otherIndex.1) { return false; }
        // The other half can be on either side.
        const start = second.wrappingSub(size);
        return first.wrappingSub(start) >= size * 3 && start.wrappingSub(first) >= access.size as u64;
    }

    // Whether one value needs the other one.
    private function needs(self: &Pairer, later: u32, earlier: u32): bool {
        const end = self.places[earlier];
        let open = Vector.from([later]);
        let seen = Set<u32>.new();
        let inputs = Vector<u32>.new();
        while (open.pop() is Some(id)) {
            self.graph.inputs(id, &mut inputs);
            for (const other of &inputs) {
                if (*other == earlier) { return true; }
                if (self.places[*other] <= end || self.graph.values[*other].op == Do.Phi || !seen.add(*other)) { continue; }
                if (seen.length > FARTHEST) { return true; }
                open.push(*other);
            }
        }
        return false;
    }

    private function add(self: &mut Pairer, pair: Pair): usize {
        self.plan.push(pair);
        return self.plan.length - 1;
    }

    private function planFor(self: &mut Pairer, first: u32, second: u32, depth: u32): usize {
        const planned = self.plan.iterate().findIndex((pair) => pair.first == first && pair.second == second);
        if (planned != null) { return planned!; }
        if (self.known.get(&keyOf(first, second)) is Some(vector)) { return self.add(Pair { kind: Kind.Known, first, second, left: *vector, right: 0 }); }
        if (first == second) { return self.add(Pair { kind: Kind.Spread, first, second, left: 0, right: 0 }); }
        const join = Pair { kind: Kind.Join, first, second, left: 0, right: 0 };
        const (a, b) = (self.graph.values[first], self.graph.values[second]);
        if (depth == 0 || a.op != b.op || a.type != b.type || !self.isHere(first) || !self.isHere(second) || self.isTaken(first) || self.isTaken(second)) { return self.add(join); }
        if (a.op == Do.Load) {
            const isSame = a.size == b.size && !a.isVolatile && !b.isVolatile && self.timeOf(first) == self.timeOf(second);
            return self.add(isSame && self.isNext(a, b, a.size as u64) ? Pair { ...join, kind: Kind.Load } : join);
        }
        if (workOf(a.op) == null) { return self.add(join); }
        const (later, earlier) = self.places[first] > self.places[second] ? (first, second) : (second, first);
        if (self.needs(later, earlier)) { return self.add(join); }
        const own = self.add(Pair { ...join, kind: Kind.Work });
        const isSwapped = (a.op == Do.FloatAdd || a.op == Do.FloatMultiply) && self.likeness(a.a, b.b) + self.likeness(a.b, b.a) > self.likeness(a.a, b.a) + self.likeness(a.b, b.b);
        const left = self.planFor(a.a, isSwapped ? b.b : b.a, depth - 1);
        const right = self.planFor(a.b, isSwapped ? b.a : b.b, depth - 1);
        self.plan[own].left = left as u32;
        self.plan[own].right = right as u32;
        return own;
    }

    private function timeOf(self: &Pairer, id: u32): u32 { return self.times[self.places[id] as usize - 1]; }

    // A value can only be in one vector.
    private function isTaken(self: &Pairer, id: u32): bool { return self.lanes.has(&id) || self.sums.has(&id) || self.plan.iterate().some((pair) => isNew(pair) && (pair.first == id || pair.second == id)); }

    // How much two values look as if they belong together.
    private function likeness(self: &Pairer, first: u32, second: u32): u32 {
        if (self.known.has(&keyOf(first, second))) { return 4; }
        if (first == second) { return 2; }
        const (a, b) = (self.graph.values[first], self.graph.values[second]);
        if (a.op != b.op) { return 0; }
        return a.op == Do.Load ? (self.isNext(a, b, a.size as u64) ? 3 : 0) : 1;
    }

    // Instructions that the plan saves. Two values at its end are about to go.
    private function savings(self: &Pairer, end: u32, other: u32): i32 {
        let inside = Set.from([end, other]);
        for (const pair of &self.plan) { if (isNew(pair)) { inside.add(pair.first); inside.add(pair.second); } }
        let out: i32 = 0;
        for (const pair of &self.plan) {
            if (pair.kind == Kind.Spread || pair.kind == Kind.Join) { out -= 1; continue; }
            if (isNew(pair)) { out += 1; }
            for (const id of [pair.first, pair.second]) {
                const isUsed = self.isOuter[*id] || self.users[*id].iterate().some((user) => !inside.has(user) && !self.isGone(*user));
                // Somebody still needs the number itself, or no longer does.
                if (isNew(pair) && isUsed) { out -= 1; }
            }
        }
        return out;
    }

    // Instructions that the whole block saves.
    private function saved(self: &Pairer): i32 {
        let out = self.writes.length as i32 / 2;
        for (const (_, vector) of &self.known) {
            const op = self.graph.values[*vector].op;
            out += op == Do.Spread || op == Do.JoinLanes ? -1 : 1;
        }
        for (const (id, _) of &self.lanes) {
            if (self.isOuter[*id] || self.users[*id].iterate().some((user) => !self.isGone(*user))) { out -= 1; }
        }
        return out;
    }

    private function isGone(self: &Pairer, id: u32): bool { return self.lanes.has(&id) || self.writes.has(&id) || self.sums.has(&id); }

    private function accept(self: &mut Pairer, root: usize): u32 {
        let made = Vector.filled(0 as u32, self.plan.length);
        return self.build(root, &mut made);
    }

    // Create a vector without a place in the code.
    private function build(self: &mut Pairer, at: usize, made: &mut Vector<u32>): u32 {
        if (made[at] != 0) { return made[at]; }
        const pair = self.plan[at];
        const (kind, first, second) = (pair.kind, pair.first, pair.second);
        const value = self.graph.values[first];
        const size: u8 = value.type == Type.Double ? 8 : 4;
        const empty = Value { ...NOTHING, type: Type.Vector, size: size, block: self.block };
        const vector = match (kind) {
            Known => pair.left,
            Spread => self.create(Value { ...empty, op: Do.Spread, a: first }),
            Join => self.create(Value { ...empty, op: Do.JoinLanes, a: first, b: second }),
            Load => self.create(Value { ...value, type: Type.Vector, size: size * 2 }),
            Work => {
                const left = self.build(pair.left as usize, made);
                const right = self.build(pair.right as usize, made);
                self.create(Value { ...empty, op: Do.Lanes, kind: (workOf(value.op) ?? LaneWork.FloatAdd) as u8, a: left, b: right, node: value.node })
            },
        };
        if (kind == Kind.Load) { self.places[vector] = self.places[first].min(self.places[second]); }
        made[at] = vector;
        self.known.set(keyOf(first, second), vector);
        if (kind == Kind.Work || kind == Kind.Load) {
            self.lanes.set(first, Lane { vector: vector, place: 0 });
            self.lanes.set(second, Lane { vector: vector, place: 1 });
        }
        return vector;
    }

    private function create(self: &mut Pairer, value: Value): u32 {
        self.isOuter.push(false);
        self.places.push(0);
        return self.graph.create(value);
    }

    // Write the code again. Everything that others could notice keeps its
    // order, and vectors go where somebody needs them first. Returns false if
    // two of them need each other.
    private function order(self: &mut Pairer): bool {
        self.isDone = Vector.filled(false, self.graph.values.length);
        self.isOpen = Vector.filled(false, self.graph.values.length);
        for (const n of 0..self.code.length) {
            const id = self.code[n];
            self.now = self.times[n];
            const value = self.graph.values[id];
            if (self.lanes.get(&id) is Some(lane)) {
                const vector = lane.vector;
                if (value.op == Do.Load && !self.emit(vector)) { return false; }
                continue;
            }
            if (self.writes.get(&id) is Some(found)) {
                const (vector, lower) = *found;
                if (vector == 0) { continue; }
                self.changes.push(Change.Number(id, value));
                const low = self.graph.values[lower];
                self.graph.values[id] = Value { ...value, a: low.a, number: low.number, size: value.size * 2, b: vector };
            }
            if (self.sums.get(&id) is Some(found)) {
                self.changes.push(Change.Number(id, value));
                self.graph.values[id] = Value { ...value, op: Do.SumLanes, kind: LaneWork.FloatAdd as u8, size: value.type == Type.Double ? 8 : 4, a: *found, b: 0 };
            }
            if (!self.emit(id)) { return false; }
        }
        // Others need the numbers themselves.
        let map = Vector<u32>.new();
        for (const n of 0..self.code.length) {
            const id = self.code[n];
            if (!self.isOuter[id] || !self.lanes.has(&id)) { continue; }
            const own = self.resolve(id);
            if (own == 0) { return false; }
            if (map.isEmpty()) { map = Vector.filled(0 as u32, self.graph.values.length); }
            map.resize(self.graph.values.length, 0);
            map[id] = own;
        }
        self.graph.blocks[self.block].code = replace(&mut self.out, Vector.new());
        if (!map.isEmpty()) { self.graph.rename(&map); }
        return true;
    }

    // Put a value into the code, and before it what it needs.
    private function emit(self: &mut Pairer, id: u32): bool {
        if (self.isDone[id]) { return true; }
        if (self.isOpen[id]) { return false; }
        const value = self.graph.values[id];
        const at = self.places[id];
        // Only what nobody notices may come earlier than it did.
        if (at != 0 && !isPure(value.op) && self.times[at as usize - 1] != self.now) { return false; }
        self.isOpen[id] = true;
        if (value.op != Do.Phi) {
            const a = hasFirst(value.op) ? self.resolve(value.a) : value.a;
            const (b, c) = (self.resolve(value.b), self.resolve(value.c));
            if (hasFirst(value.op) && value.a != 0 && a == 0 || value.b != 0 && b == 0 || value.c != 0 && c == 0) { return false; }
            if (a != value.a || b != value.b || c != value.c) {
                self.changes.push(Change.Number(id, value));
                self.graph.values[id] = Value { ...value, a: a, b: b, c: c };
            }
            if (value.list != 0) {
                let list = self.graph.lists[value.list].clone();
                for (let n: usize = 1; n < list.length; n += 2) {
                    const own = self.resolve(list[n]);
                    if (own == 0) { return false; }
                    list[n] = own;
                }
                const before = replace(&mut self.graph.lists[value.list], list);
                self.changes.push(Change.List(value.list, before));
            }
        }
        self.isDone[id] = true;
        self.out.push(id);
        return true;
    }

    // The value to use in place of another one. Zero if there is none.
    private function resolve(self: &mut Pairer, id: u32): u32 {
        if (id == 0 || self.graph.values[id].block != self.block) { return id; }
        if (self.lanes.get(&id) is Some(lane)) {
            const (vector, place) = (lane.vector, lane.place);
            if (self.taken.get(&id) is Some(own)) { return *own; }
            if (!self.emit(vector)) { return 0; }
            const type = self.graph.values[id].type;
            const own = self.graph.create(Value { ...NOTHING, op: Do.TakeLane, type: type, kind: place, size: type == Type.Double ? 8 : 4, a: vector, block: self.block });
            self.isDone.push(true);
            self.isOpen.push(false);
            self.places.push(0);
            self.out.push(own);
            self.taken.set(id, own);
            return own;
        }
        return self.emit(id) ? id : 0;
    }
}

function isNew(pair: &Pair): bool { return pair.kind == Kind.Work || pair.kind == Kind.Load; }
