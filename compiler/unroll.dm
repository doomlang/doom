// Replaces short loops by their rounds.
//
// When a loop always runs the same few times, a copy of its blocks for each
// round needs no counter, and every round knows its index. Places in arrays
// then become fixed, and values can stay in registers between the rounds.
import { copyList, copyValue, demote, enterFrom, mapped } from "./flow.dm";
import { conditionFrom, Do, End, Graph, Loops, NOWHERE, Paths, Type } from "./graph.dm";
import { entrance } from "./loops.dm";
import { bytesOf, extended, holds } from "./simplify.dm";

const MOST_ROUNDS: usize = 8;
// What all rounds of a loop may weigh, and the whole function.
const MOST_WEIGHT: usize = 320;
const LIMIT: usize = 2000;

// Returns whether any loop changed. `promote` has to follow, and loops that
// were inside of others may be ready after that.
export function unroll(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    let size = graph.weight();
    let isChanged = false;
    let isDone = Vector.filled(false, loops.list.length);
    for (const n of 0..loops.list.length as u32) {
        const parent = loops.list[n].parent;
        // The copies of an outer loop have copies of this one.
        if (parent != NOWHERE && isDone[parent]) { isDone[n] = true; continue; }
        const rounds = roundsOf(graph, &paths, &loops, n) ?? continue;
        let weight: usize = 0;
        for (const block of &paths.order) { if (loops.contains(n, *block)) { weight += graph.weightOf(*block); } }
        if (weight * rounds > MOST_WEIGHT || size + weight * rounds > LIMIT) { continue; }
        size += weight * rounds;
        isDone[n] = true;
        isChanged = true;
        peel(graph, &paths, &loops, n, rounds);
    }
    return isChanged;
}

// How often a loop runs, if that is clear and not too often.
function roundsOf(graph: &Graph, paths: &Paths, loops: &Loops, own: u32): usize | null {
    const header = loops.list[own].header;
    const from = &graph.blocks[header].from;
    const isInside = (block: u32): bool => (block as usize) < loops.of.length && loops.contains(own, block);
    for (const block of &paths.order) {
        const source = &graph.blocks[*block];
        if (!isInside(*block) || source.end != End.Branch || isInside(source.yes) == isInside(source.no)) { continue; }
        // Every round has to come here.
        if (!from.iterate().every((other) => !isInside(*other) || paths.dominates(*block, *other))) { continue; }
        const test = graph.values[source.test];
        if (test.op != Do.Compare) { continue; }
        for (const id of &graph.blocks[header].code) {
            const counter = graph.values[*id];
            if (counter.op != Do.Phi || counter.type != Type.Short && counter.type != Type.Long) { continue; }
            let (first, next) = (0 as u32, 0 as u32);
            let isFine = true;
            for (const n of 0..from.length) {
                const item = graph.lists[counter.list][n];
                if (isInside(from[n])) { isFine = isFine && (next == 0 || next == item); next = item; } else { isFine = isFine && (first == 0 || first == item); first = item; }
            }
            if (!isFine || graph.values[first].op != Do.Constant) { continue; }
            let value = graph.values[first].number;
            for (const round of 1..MOST_ROUNDS + 1) {
                const left = valueOf(graph, test.a, *id, value, 4) ?? break;
                const right = valueOf(graph, test.b, *id, value, 4) ?? break;
                const isYes = holds(conditionFrom(test.kind), left, right, test.size as u64);
                if (!isInside(isYes ? source.yes : source.no)) { return Some(round); }
                value = valueOf(graph, next, *id, value, 4) ?? break;
            }
        }
    }
    return null;
}

// What a value is when the counter has a certain value.
function valueOf(graph: &Graph, id: u32, counter: u32, number: u64, depth: u32): u64 | null {
    if (id == counter) { return Some(number); }
    const value = graph.values[id];
    if (value.op == Do.Constant) { return Some(value.number); }
    if (depth == 0) { return null; }
    match (value.op) {
        Add | AddChecked | Subtract | SubtractChecked => {
            const left = valueOf(graph, value.a, counter, number, depth - 1) ?? return null;
            const right = valueOf(graph, value.b, counter, number, depth - 1) ?? return null;
            const isSum = value.op == Do.Add || value.op == Do.AddChecked;
            return Some(extended(isSum ? left.wrappingAdd(right) : left.wrappingSub(right), bytesOf(value.type), false));
        },
        Extend => {
            const inner = valueOf(graph, value.a, counter, number, depth - 1) ?? return null;
            return Some(extended(inner, value.size as u64, value.isSigned));
        },
        Narrow => { return valueOf(graph, value.a, counter, number, depth - 1); },
        _ => { return null; },
    }
}

// Put copies of a loop before it, one for each round. The original stays for
// more rounds, until somebody finds out that there are none.
function peel(graph: &mut Graph, paths: &Paths, loops: &Loops, own: u32, rounds: usize): void {
    const header = loops.list[own].header;
    const isInside = (block: u32): bool => (block as usize) < loops.of.length && loops.contains(own, block);
    let blocks = Vector<u32>.new();
    for (const block of &paths.order) { if (isInside(*block)) { blocks.push(*block); } }
    separate(graph, &blocks, isInside);
    for (const _ of 0..rounds) {
        const before = entrance(graph, header, isInside);
        const way = graph.blocks[header].from.iterate().findIndex((from) => *from == before) ?? return;
        // The way into the loop leads to the copy.
        const first = copyLoop(graph, &blocks, before, false);
        graph.blocks[before].yes = first;
        graph.blocks[header].from.removeAt(way);
        for (const id of graph.blocks[header].code.clone().intoIterator()) {
            const value = graph.values[id];
            if (value.op == Do.Phi) { graph.lists[value.list].removeAt(way); }
        }
    }
}

// Copy the blocks of a loop, whose header is the first one. The copy is reached
// from the block `before`. It is a loop of its own, or a single round that leads
// to the original. Returns the header of the copy.
export function copyLoop(graph: &mut Graph, blocks: &Vector<u32>, before: u32, isLoop: bool): u32 {
    const header = blocks[0];
    const way = graph.blocks[header].from.iterate().findIndex((from) => *from == before) ?? 0;
    let places = Map<u32, u32>.new();
    let map = Map<u32, u32>.new();
    for (const block of blocks) { const copy = graph.addBlock(); places.set(*block, copy); }
    const isChosen = (block: u32): bool => isLoop || block != header;
    if (!isLoop) {
        for (const id of &graph.blocks[header].code) {
            const value = graph.values[*id];
            if (value.op == Do.Phi) { map.set(*id, graph.lists[value.list][way]); }
        }
    }
    let choices = Vector<(u32, u32)>.new();
    for (const block of blocks) {
        const copy = mapped(&places, *block);
        for (const id of graph.blocks[*block].code.clone().intoIterator()) {
            const value = graph.values[id];
            if (value.op != Do.Phi) {
                const made = copyValue(graph, id, copy, &map);
                map.set(id, made);
                graph.blocks[copy].code.push(made);
            } else if (isChosen(*block)) {
                // Choices can take values that come later.
                const made = graph.create({ ...value, block: copy });
                choices.push((made, value.list));
                map.set(id, made);
                graph.blocks[copy].code.push(made);
            }
        }
    }
    for (const (made, list) of &choices) { const given = copyList(graph, *list, true, &map); graph.values[*made].list = given; }
    for (const block of blocks) {
        const copy = mapped(&places, *block);
        const (end, test, yes, no, list) = (graph.blocks[*block].end, graph.blocks[*block].test, graph.blocks[*block].yes, graph.blocks[*block].no, graph.blocks[*block].list);
        const ownList = copyList(graph, list, false, &map);
        const from = graph.blocks[*block].from.iterate().map((other) => mapped(&places, *other)).collect();
        const leads = (next: u32): u32 => isChosen(next) ? mapped(&places, next) : next;
        const target = &mut graph.blocks[copy];
        target.end = end;
        target.test = mapped(&map, test);
        target.list = ownList;
        target.from = isChosen(*block) ? from : Vector.from([before]);
        target.yes = end == End.Jump || end == End.Branch ? leads(yes) : 0;
        target.no = end == End.Branch ? leads(no) : 0;
        if ((end == End.Jump || end == End.Branch) && leads(yes) == yes) { enterFrom(graph, yes, *block, copy, &map); }
        if (end == End.Branch && leads(no) == no) { enterFrom(graph, no, *block, copy, &map); }
    }
    return mapped(&places, header);
}

// Others get the values of a loop from memory, so that it can have copies.
export function separate(graph: &mut Graph, blocks: &Vector<u32>, isInside: (u32) => bool): void {
    for (const block of blocks) { if (isUsedOutside(graph, *block, isInside)) { demote(graph, *block); } }
}

function isUsedOutside(graph: &Graph, block: u32, isInside: (u32) => bool): bool {
    let inputs = Vector<u32>.new();
    const mine = (id: u32): bool => id != 0 && graph.values[id].block == block && graph.values[id].op != Do.Constant && graph.values[id].op != Do.Slot;
    for (const n of 0..graph.blocks.length as u32) {
        const other = &graph.blocks[n];
        if (other.end == End.None || isInside(n)) { continue; }
        for (const id of &other.code) {
            graph.inputs(*id, &mut inputs);
            // A choice outside gets a value for each copy.
            if (graph.values[*id].op == Do.Phi) { inputs.retain((item) => !other.from.iterate().some((from) => isInside(*from))); }
            if (inputs.iterate().some((item) => mine(*item))) { return true; }
        }
        if (mine(other.test)) { return true; }
        const list = &graph.lists[other.list];
        for (let k: usize = 1; k < list.length; k += 2) { if (mine(list[k])) { return true; } }
    }
    return false;
}
