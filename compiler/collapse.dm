// Makes one loop out of a search inside of a loop.
//
// `list.iterate().filter(test).sum()` asks for the next number again and again,
// and every time a loop looks for it. Both go through the same list, and the end
// of the list ends both. A single loop does the same, and other steps
// understand it.
import { Do, End, Graph, Loops, Paths } from "./graph.dm";

// What the outer loop may do with every number that the inner one finds.
const HEAVIEST: usize = 60;

// Returns whether any loop is gone.
export function collapseLoops(graph: &mut Graph): bool {
    let isChanged = false;
    while (collapseOne(graph)) { isChanged = true; }
    return isChanged;
}

function collapseOne(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    for (const n of 0..loops.list.length as u32) {
        const inner = &loops.list[n];
        if (inner.parent < loops.list.length as u32 && canCollapse(graph, &loops, n)) {
            merge(graph, loops.list[inner.parent].header, inner.header);
            return true;
        }
    }
    return false;
}

function canCollapse(graph: &Graph, loops: &Loops, own: u32): bool {
    const inner = &loops.list[own];
    const outer = &loops.list[inner.parent];
    const (first, second) = (&graph.blocks[outer.header], &graph.blocks[inner.header]);
    // The outer loop starts with the search.
    if (outer.header == 0 || first.end != End.Jump || first.yes != inner.header || !first.code.iterate().every((id) => graph.values[*id].op == Do.Phi)) { return false; }
    // Nothing else leads to the search from outside.
    if (second.from.iterate().filter((from) => !loops.contains(own, **from)).count() != 1) { return false; }
    // The end of the search ends both loops.
    if (second.end != End.Branch || loops.contains(inner.parent, second.yes) && loops.contains(inner.parent, second.no)) { return false; }
    if (loops.list.iterate().filter((loop) => loop.parent == inner.parent).count() != 1) { return false; }
    let weight: usize = 0;
    for (const block of &outer.blocks) { if (!loops.contains(own, *block)) { weight += graph.weightOf(*block); } }
    // A block can only lead somewhere once.
    return weight <= HEAVIEST && !first.from.iterate().some((from) => second.from.contains(from));
}

// Lead everyone who comes to the outer loop to the inner one.
function merge(graph: &mut Graph, outer: u32, inner: u32): void {
    const from = graph.blocks[outer].from.clone();
    const at = graph.blocks[inner].from.iterate().findIndex((block) => *block == outer).expect("the way into a loop");
    const choices = graph.blocks[outer].code.clone();
    graph.blocks[inner].from.removeAt(at);
    for (const id of graph.blocks[inner].code.clone().intoIterator()) {
        const value = graph.values[id];
        if (value.op != Do.Phi) { continue; }
        const given = graph.lists[value.list].removeAt(at);
        const isChoice = choices.contains(&given);
        for (const n of 0..from.length) {
            const own = isChoice ? graph.lists[graph.values[given].list][n] : given;
            graph.lists[value.list].push(own);
        }
    }
    // What only the outer loop changes stays as it is while the search goes on.
    const kept = graph.blocks[inner].from.length;
    for (const id of &choices) {
        const list = graph.values[*id].list;
        let items = Vector.filled(*id, kept);
        items.append(&graph.lists[list]);
        graph.lists[list] = items;
        graph.values[*id].block = inner;
    }
    graph.blocks[inner].from.append(&from);
    let code = choices.clone();
    code.append(&graph.blocks[inner].code);
    graph.blocks[inner].code = code;
    for (const before of &from) {
        const block = &mut graph.blocks[*before];
        if (block.yes == outer) { block.yes = inner; }
        if (block.end == End.Branch && block.no == outer) { block.no = inner; }
    }
    const empty = &mut graph.blocks[outer];
    empty.end = End.None;
    empty.code.clear();
    empty.from.clear();
}
