// Lets functions return early without a frame.
//
// Many functions look at their arguments and are done, as in
// `if (n < 2) { return n; }`. Such a start needs no frame and no registers that
// belong to the caller. This file finds it, and gives the rest of the function
// its own copies of the values, so that only those survive calls.
import { Do, End, Graph, isCall, isFixed, isPure, ON_STACK, Paths, renamed, Value } from "./graph.dm";
import { replace } from "std/memory";

// A `Phi` of this kind is a copy that does not share its register.
export const APART: u8 = 1;
// Blocks of a start. What takes longer does not notice its frame.
const LONGEST: usize = 12;

export struct Start {
    // The block that needs the frame first, or 0 without such a start.
    entrance: u32;
    isEarly: Vector<bool>;
}

export function divideStart(graph: &mut Graph): Start {
    if (!graph.blocks.iterate().some((block) => block.code.iterate().some((id) => isCall(graph.values[*id].op)))) {
        return Start { entrance: 0, isEarly: Vector.new() };
    }
    const paths = Paths.new(graph);
    for (let count = LONGEST.min(paths.order.length - 1); count > 0; count -= 1) {
        const isEarly = findStart(graph, &paths, count) ?? continue;
        return separate(graph, isEarly);
    }
    return Start { entrance: 0, isEarly: Vector.new() };
}

// The blocks that lead to an early end among the first `count`. Returns null if
// there are none, or if the rest starts at more than one place.
function findStart(graph: &Graph, paths: &Paths, count: usize): Vector<bool> | null {
    let isEarly = Vector.filled(false, graph.blocks.length);
    for (const id of &paths.order[..count]) {
        isEarly[*id] = graph.blocks[*id].from.iterate().every((from) => isEarly[*from]) && needsNothing(graph, *id);
    }
    for (let n = count; n > 0; n -= 1) {
        const id = paths.order[n - 1];
        const block = &graph.blocks[id];
        isEarly[id] = isEarly[id] && match (block.end) {
            Return => true,
            Jump => isEarly[block.yes] || isLastPart(graph, block.yes),
            Branch => isEarly[block.yes] || isEarly[block.no],
            _ => false,
        };
    }
    if (!isEarly[0]) { return null; }
    let rest: u32 = 0;
    for (const id of &paths.order[..count]) {
        const block = &graph.blocks[*id];
        if (!isEarly[*id] || block.end == End.Return) { continue; }
        for (const next of [block.yes, block.end == End.Branch ? block.no : block.yes]) {
            if (isEarly[*next] || block.end == End.Jump && isLastPart(graph, *next)) { continue; }
            if (rest != 0 && rest != *next) { return null; }
            rest = *next;
        }
    }
    return rest == 0 ? null : Some(isEarly);
}

// Whether a block works without a frame.
function needsNothing(graph: &Graph, id: u32): bool {
    const block = &graph.blocks[id];
    if (block.end == End.Stop || block.end == End.None) { return false; }
    let inputs = Vector<u32>.new();
    for (const own of &block.code) {
        const value = graph.values[*own];
        if (isFixed(value.op)) { continue; }
        match (value.op) {
            Parameter => { if ((value.number & ON_STACK as u64) != 0) { return false; } },
            Load | Store | Phi => {},
            _ => { if (!isPure(value.op)) { return false; } },
        }
        graph.inputs(*own, &mut inputs);
        if (inputs.iterate().some((other) => graph.values[*other].op == Do.Slot)) { return false; }
    }
    return true;
}

// Whether a block only returns, so that every block before it can do that.
function isLastPart(graph: &Graph, id: u32): bool {
    const block = &graph.blocks[id];
    return block.end == End.Return && block.code.iterate().every((own) => graph.values[*own].op == Do.Phi);
}

function separate(graph: &mut Graph, isEarly: Vector<bool>): Start {
    const count = graph.blocks.length as u32;
    for (const id of 0..count) {
        const next = graph.blocks[id].yes;
        if (isEarly[id] && graph.blocks[id].end == End.Jump && !isEarly[next] && isLastPart(graph, next)) { returnFrom(graph, id, next); }
    }
    let rest: u32 = 0;
    let before = Vector<u32>.new();
    for (const id of 0..count) {
        if (!isEarly[id]) { continue; }
        const (end, yes, no) = (graph.blocks[id].end, graph.blocks[id].yes, graph.blocks[id].no);
        if (end == End.Return) { continue; }
        if (!isEarly[yes]) { rest = yes; before.push(id); }
        if (end == End.Branch && !isEarly[no]) { rest = no; before.push(id); }
    }
    // The start goes through `entrance`, which builds the frame, to `copies`.
    const (entrance, copies) = (graph.addBlock(), graph.addBlock());
    for (const id of &before) {
        if (graph.blocks[*id].yes == rest) { graph.blocks[*id].yes = entrance; }
        if (graph.blocks[*id].end == End.Branch && graph.blocks[*id].no == rest) { graph.blocks[*id].no = entrance; }
    }
    graph.jump(entrance, copies);
    graph.jump(copies, rest);
    graph.blocks[entrance].from = before.clone();
    graph.blocks[copies].from.push(entrance);
    // What the rest chooses between the ends of the start is decided before.
    const old = replace(&mut graph.blocks[rest].from, [copies].toVector());
    const positions = (0..old.length).filter((n) => before.contains(old[*n])).collect();
    for (const n of 0..old.length) { if (!positions.contains(n)) { graph.blocks[rest].from.push(old[n]); } }
    for (const id of graph.blocks[rest].code.clone().intoIterator()) {
        const value = graph.values[id];
        if (value.op != Do.Phi) { continue; }
        let (given, others) = (Vector<u32>.new(), Vector<u32>.new());
        for (const from of &before) { given.push(graph.lists[value.list][old.indexOf(*from)!]); }
        for (const n of 0..old.length) { if (!positions.contains(n)) { others.push(graph.lists[value.list][n]); } }
        const list = graph.addList(given);
        const chosen = graph.append(entrance, Value { ...value, list: list });
        others.insert(0, chosen);
        graph.lists[value.list] = others;
    }
    copyValues(graph, &isEarly, entrance, copies);
    let all = isEarly;
    all.push(true);
    all.push(false);
    return Start { entrance: entrance, isEarly: all };
}

// Return in `id` instead of in the block behind it.
function returnFrom(graph: &mut Graph, id: u32, next: u32): void {
    const at = graph.blocks[next].from.indexOf(id)!;
    let list = graph.lists[graph.blocks[next].list].clone();
    for (let n: usize = 1; n < list.length; n += 2) {
        const value = graph.values[list[n]];
        if (value.op == Do.Phi && value.block == next) { list[n] = graph.lists[value.list][at]; }
    }
    graph.blocks[next].from.removeAt(at);
    for (const own of &graph.blocks[next].code) { graph.lists[graph.values[*own].list].removeAt(at); }
    const own = graph.addList(list);
    graph.blocks[id].end = End.Return;
    graph.blocks[id].list = own;
}

// Give everything behind the start copies of the values it uses from there.
function copyValues(graph: &mut Graph, isEarly: &Vector<bool>, entrance: u32, copies: u32): void {
    let isUsed = Vector.filled(false, graph.values.length);
    let inputs = Vector<u32>.new();
    const isRest = (id: u32): bool => id != entrance && (id as usize >= isEarly.length || !isEarly[id]);
    for (const id of 0..graph.blocks.length as u32) {
        if (!isRest(id)) { continue; }
        const block = &graph.blocks[id];
        for (const own of &block.code) {
            graph.inputs(*own, &mut inputs);
            for (const other of &inputs) { isUsed[*other] = true; }
        }
        isUsed[block.test] = true;
        const list = &graph.lists[block.list];
        for (let n: usize = 1; n < list.length; n += 2) { isUsed[list[n]] = true; }
    }
    let map = Vector.filled(0 as u32, graph.values.length);
    for (const id of 0..graph.blocks.length as u32) {
        if (isRest(id)) { continue; }
        for (const own of graph.blocks[id].code.clone().intoIterator()) {
            const value = graph.values[own];
            if (!isUsed[own] || isFixed(value.op)) { continue; }
            const list = graph.addList([own].toVector());
            const copy = graph.append(copies, Value { ...value, op: Do.Phi, kind: APART, a: 0, b: 0, c: 0, list: list, number: 0 });
            map[own] = copy;
        }
    }
    for (const id of 0..graph.blocks.length as u32) {
        if (!isRest(id) || id == copies) { continue; }
        for (const own of graph.blocks[id].code.clone().intoIterator()) { graph.renameInputs(own, &map); }
        const (test, list) = (graph.blocks[id].test, graph.blocks[id].list);
        graph.blocks[id].test = renamed(&map, test);
        for (let n: usize = 1; n < graph.lists[list].length; n += 2) { graph.lists[list][n] = renamed(&map, graph.lists[list][n]); }
    }
}
