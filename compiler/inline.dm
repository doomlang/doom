// Puts the code of a function in the place of a call.
//
// This saves the call itself, but what matters more is that the other passes
// then see both sides: references to variables disappear, closures become
// plain code, and checks meet the conditions that make them unnecessary.
import { Do, End, Graph, hasFirst, Loops, NOTHING, Paths, stackOffset, ON_STACK, Type, Value } from "./graph.dm";
import { Symbol } from "./units.dm";

// Functions up to this weight are smaller than what a call costs, more or less.
const SMALL: usize = 12;
const MEDIUM: usize = 20;
// Inside of loops, and when an argument is a function that is known.
const LARGE: usize = 50;
// When nobody else calls it.
const ONCE: usize = 300;
// A function stops to grow at this weight.
const LIMIT: usize = 4000;
// Variables on the stack with more bytes stay in their own function, which
// keeps those that call themselves small.
const MOST_ROOM: usize = 1024;

// The functions that can be put in place of a call.
export struct Library {
    graphs: Vector<Graph>;
    // Where the graph for each symbol is.
    places: Map<u64, u32>;
    private weights: Vector<usize>;
    private uses: Vector<u32>;
    // Whether a function calls itself, or needs a lot of memory.
    private isSeparate: Vector<bool>;
    // Functions that give a list more memory. They run rarely, but are called
    // in many places, and a copy in each of them would be a lot of code.
    private growing: Map<u32, bool>;

    function new(graphs: Vector<Graph>, places: Map<u64, u32>, growing: Map<u32, bool>): Library {
        let out = Library { graphs: graphs, places: places, weights: Vector.new(), uses: Vector.new(), isSeparate: Vector.new(), growing: growing };
        out.uses.resize(out.graphs.length, 0);
        out.weights.resize(out.graphs.length, 0);
        out.isSeparate.resize(out.graphs.length, false);
        for (const n of 0..out.graphs.length as u32) {
            out.measure(n);
            for (const place of out.callees(n).intoIterator()) { out.uses[place] += 1; }
        }
        return out;
    }

    private function measure(self: &mut Library, place: u32): void {
        const graph = &self.graphs[place];
        let room: usize = 0;
        for (const slot of &graph.slots) { room += slot.size; }
        const isSeparate = room > MOST_ROOM || self.callees(place).contains(&place);
        self.weights[place] = graph.weight();
        self.isSeparate[place] = isSeparate || self.growing.has(&place);
    }

    private function callees(self: &Library, place: u32): Vector<u32> {
        let out = Vector<u32>.new();
        for (const key of referencesOf(&self.graphs[place]).intoIterator()) { if (self.find(key) is Some(other)) { out.push(other); } }
        return out;
    }

    // Use a better version of a function from now on.
    function replace(self: &mut Library, place: u32, graph: Graph): void {
        self.graphs[place] = graph;
        self.measure(place);
    }

    // Groups of functions that only call those of earlier groups, except for
    // circles.
    function layers(self: &Library): Vector<Vector<u32>> {
        const count = self.graphs.length;
        let out = Vector<Vector<u32>>.new();
        // 0 is for functions that nobody looked at, and 1 for open ones.
        let depths = Vector.filled(0 as u32, count);
        let lists = Vector<Vector<u32>>.new();
        for (const n of 0..count as u32) { lists.push(self.callees(n)); }
        for (const root of 0..count as u32) {
            if (depths[root] != 0) { continue; }
            let stack = Vector<(u32, usize)>.from([(root, 0)]);
            depths[root] = 1;
            while (stack.pop() is Some((id, step))) {
                if (step < lists[id].length) {
                    stack.push((id, step + 1));
                    const next = lists[id][step];
                    if (depths[next] == 0) { depths[next] = 1; stack.push((next, 0)); }
                    continue;
                }
                let depth: u32 = 2;
                for (const other of &lists[id]) { if (*other != id && depths[*other] > 1) { depth = depth.max(depths[*other] + 1); } }
                depths[id] = depth;
                while (out.length < depth as usize - 1) { out.push(Vector.new()); }
                out[depth as usize - 2].push(id);
            }
        }
        return out;
    }

    // Somebody else needs the function too.
    function keep(self: &mut Library, key: u64): void {
        const place = match (self.places.get(&key)) { Some(found) => *found as usize, None => { return; } };
        self.uses[place] += 2;
    }

    function find(self: &Library, key: u64): u32 | null { return match (self.places.get(&key)) { Some(found) => Some(*found), None => null }; }
}

// Symbols of functions that a graph calls or takes the address of.
export function referencesOf(graph: &Graph): Vector<u64> {
    let out = Vector<u64>.new();
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            const value = graph.values[*id];
            if (value.op == Do.Call || value.op == Do.Address) { out.push(value.number); }
        }
    }
    return out;
}

// Replace the calls that are worth it. `own` is the symbol of the function
// itself. Returns whether there were any.
export function inline(graph: &mut Graph, own: u64, library: &Library, paths: &Paths): bool {
    const loops = Loops.new(graph, paths);
    let size = graph.weight();
    // Busy places first
    let calls = Vector<(u32, u32, u32)>.new();
    for (const block of &paths.order) {
        // Nobody waits for what happens before the program stops.
        if (graph.blocks[*block].end == End.Stop) { continue; }
        for (const id of &graph.blocks[*block].code) {
            const value = graph.values[*id];
            if (value.op != Do.Call || value.number == own) { continue; }
            const place = library.find(value.number) ?? continue;
            calls.push((loops.depth(*block), *id, place));
        }
    }
    const slots = slotsWithFunctions(graph);
    calls.asMutSlice().sortBy((a, b) => b.0.compare(&a.0));
    let map = Vector.filled(0 as u32, graph.values.length);
    let isChanged = false;
    for (const (depth, id, place) of &calls) {
        const weight = library.weights[*place];
        if (library.isSeparate[*place]) { continue; }
        let limit = *depth > 0 ? LARGE : MEDIUM;
        if (library.uses[*place] == 1) { limit = ONCE; }
        if (hasFunction(graph, *id, &slots)) { limit = limit.max(LARGE * 3); }
        if (weight > SMALL && (weight > limit || size + weight > LIMIT)) { continue; }
        if (!insert(graph, *id, &library.graphs[*place], &mut map)) { continue; }
        size += weight;
        isChanged = true;
    }
    if (isChanged) { graph.rename(&map); }
    return isChanged;
}

// Variables that hold the address of a function, such as an iterator with a
// closure.
function slotsWithFunctions(graph: &Graph): Vector<bool> {
    let out = Vector.filled(false, graph.slots.length);
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            const value = graph.values[*id];
            if (value.op != Do.Store || graph.values[value.a].op != Do.Slot) { continue; }
            if (isFunction(graph.values[value.b])) { out[graph.values[value.a].a] = true; }
        }
    }
    return out;
}

// Whether a call passes the address of a function, directly or in a variable.
function hasFunction(graph: &Graph, id: u32, slots: &Vector<bool>): bool {
    const list = &graph.lists[graph.values[id].list];
    for (let n: usize = 1; n < list.length; n += 2) {
        const value = graph.values[list[n]];
        if (isFunction(value) || value.op == Do.Slot && slots[value.a]) { return true; }
    }
    return false;
}

// Whether a value is the address of a function of the program.
export function isFunction(value: Value): bool {
    const kind = value.number >> 32;
    return value.op == Do.Address && (kind == Symbol.Function as u64 || kind == Symbol.Wrapper as u64 || kind == Symbol.Receiver as u64);
}

function isSameLocation(left: u32, right: u32): bool {
    if ((left & ON_STACK) != 0 && (right & ON_STACK) != 0) { return stackOffset(left) == stackOffset(right); }
    return left == right;
}

function found(list: &Vector<u32>, location: u32): u32 {
    for (let n: usize = 0; n + 1 < list.length; n += 2) { if (isSameLocation(list[n], location)) { return list[n + 1]; } }
    return 0;
}

// Whether a value can be passed as another type.
function canPass(from: Type, to: Type): bool {
    const isInteger = (from == Type.Short || from == Type.Long) && (to == Type.Short || to == Type.Long);
    return from == to || isInteger;
}

// The value as a caller and a function see it. The upper half of a short
// integer is unknown, so any value is fine for it.
function passed(graph: &mut Graph, block: u32, value: u32, type: Type): u32 {
    const from = graph.values[value].type;
    if (from == type) { return value; }
    if (type == Type.Short) { return graph.append(block, Value { ...NOTHING, op: Do.Narrow, type: Type.Short, a: value }); }
    return graph.append(block, Value { ...NOTHING, op: Do.Extend, type: Type.Long, size: 4, a: value });
}

function insert(graph: &mut Graph, id: u32, body: &Graph, map: &mut Vector<u32>): bool {
    const call = graph.values[id];
    const list = graph.lists[call.list].clone();
    // Both sides have to agree about what is passed.
    for (const block of &body.blocks) {
        for (const own of &block.code) {
            const value = body.values[*own];
            if (value.op != Do.Parameter) { continue; }
            const given = found(&list, value.number as u32);
            if (given == 0 || !canPass(graph.values[given].type, value.type)) { return false; }
        }
    }
    const block = call.block;
    const at = graph.blocks[block].code.iterate().findIndex((item) => *item == id) ?? return false;
    let results = Vector<u32>.new();
    for (const other of &graph.blocks[block].code) { if (graph.values[*other].op == Do.Result && graph.values[*other].a == id) { results.push(*other); } }
    for (const other of &body.blocks) {
        if (other.end != End.Return) { continue; }
        const given = other.list == 0 ? Vector.new() : body.lists[other.list].clone();
        for (const result of &results) {
            const value = graph.values[*result];
            const own = found(&given, value.number as u32);
            if (own == 0 || !canPass(body.values[own].type, value.type)) { return false; }
        }
    }

    // The code after the call goes to a block of its own.
    const rest = graph.addBlock();
    let code = Vector<u32>.new();
    for (const n of at + 1..graph.blocks[block].code.length) {
        const own = graph.blocks[block].code[n];
        if (results.contains(&own)) { continue; }
        graph.values[own].block = rest;
        code.push(own);
    }
    graph.blocks[block].code.truncate(at);
    const (end, test, yes, no, last) = (graph.blocks[block].end, graph.blocks[block].test, graph.blocks[block].yes, graph.blocks[block].no, graph.blocks[block].list);
    graph.blocks[rest].end = end;
    graph.blocks[rest].test = test;
    graph.blocks[rest].yes = yes;
    graph.blocks[rest].no = no;
    graph.blocks[rest].list = last;
    if (end == End.Jump || end == End.Branch) { comeFrom(graph, yes, block, rest); }
    if (end == End.Branch) { comeFrom(graph, no, block, rest); }

    // Everything of the function gets new numbers behind those that exist.
    const firstBlock = graph.blocks.length as u32;
    const (values, lists, slots) = (graph.values.length as u32 - 1, graph.lists.length as u32 - 1, graph.slots.length as u32);
    let messages = Vector<u64>.new();
    for (const message of &body.messages) { messages.push(graph.message(*message)); }
    const moved = (own: u32): u32 => own == 0 ? 0 : own + values;
    for (const n of 1..body.values.length) {
        let value = body.values[n];
        if (value.op == Do.Slot) { value.a += slots; } else if (hasFirst(value.op)) { value.a = moved(value.a); }
        value.b = moved(value.b);
        value.c = moved(value.c);
        if (value.list != 0) { value.list += lists; }
        value.block += firstBlock;
        if (hasMessage(value.op)) { value.number = messages[value.number as usize]; }
        graph.values.push(value);
    }
    for (const n of 1..body.lists.length) { graph.lists.push(body.lists[n].clone()); }
    let isPhiList = Vector.filled(false, body.lists.length);
    for (const value of &body.values) { if (value.op == Do.Phi) { isPhiList[value.list] = true; } }
    for (const n of 1..body.lists.length) {
        const own = &mut graph.lists[n + lists as usize];
        for (let k: usize = isPhiList[n] ? 0 : 1; k < own.length; k += isPhiList[n] ? 1 : 2) { own[k] = moved(own[k]); }
    }
    graph.slots.append(&body.slots);
    let givers = Vector<(u32, u32)>.new();
    for (const n of 0..body.blocks.length as u32) {
        const source = &body.blocks[n];
        const own = graph.addBlock();
        let code = Vector<u32>.new();
        for (const item of &source.code) { if (body.values[*item].op != Do.Parameter) { code.push(moved(*item)); } }
        const target = &mut graph.blocks[own];
        target.code = code;
        target.end = source.end;
        target.test = moved(source.test);
        target.yes = source.yes + firstBlock;
        target.no = source.no + firstBlock;
        for (const from of &source.from) { target.from.push(*from + firstBlock); }
        if (source.end != End.Return) { continue; }
        target.end = End.Jump;
        target.yes = rest;
        givers.push((own, source.list == 0 ? 0 : source.list + lists));
    }
    map.resize(graph.values.length, 0);
    for (const n of 1..body.values.length as u32) {
        const value = body.values[n];
        if (value.op != Do.Parameter) { continue; }
        const own = passed(graph, block, found(&list, value.number as u32), value.type);
        map.resize(graph.values.length, 0);
        map[n + values] = own;
    }
    graph.jump(block, firstBlock);
    graph.blocks[firstBlock].from.push(block);
    for (const (from, _) of &givers) { graph.blocks[rest].from.push(*from); }
    for (const result of &results) {
        const type = graph.values[*result].type;
        const location = graph.values[*result].number as u32;
        let choice = Vector<u32>.new();
        for (const (from, given) of &givers) {
            const own = found(&graph.lists[*given], location);
            const value = passed(graph, *from, own, type);
            choice.push(value);
        }
        const single = choice.length == 1 ? choice[0] : 0;
        if (single != 0) {
            map.resize(graph.values.length, 0);
            map[*result] = single;
            continue;
        }
        // Without a way back, nobody reaches what follows.
        const given = graph.addList(choice);
        graph.values[*result] = Value { ...NOTHING, op: givers.isEmpty() ? (type == Type.Short || type == Type.Long ? Do.Constant : Do.Float) : Do.Phi, type: type, list: given, block: rest };
        graph.blocks[rest].code.push(*result);
    }
    graph.blocks[rest].code.append(&code);
    map.resize(graph.values.length, 0);
    return true;
}

function comeFrom(graph: &mut Graph, block: u32, from: u32, to: u32): void {
    for (const before of graph.blocks[block].from.iterateMut()) { if (*before == from) { *before = to; return; } }
}

export function hasMessage(op: Do): bool {
    return op == Do.Trap || op == Do.TrapIf || op == Do.AddChecked || op == Do.SubtractChecked || op == Do.MultiplyChecked;
}
