// Turns calls of a function to itself at its end into loops.
//
// After `return gcd(b, a % b);` nothing of the first call is needed any more,
// so the second one can begin again with other parameters. That saves the
// call, and functions without calls can become a part of those that use them.
import { disconnect } from "./flow.dm";
import { Block, Do, End, Graph, NOTHING, ON_STACK, renamed, Value } from "./graph.dm";

// A call at the end of a block, and what it passes for each parameter.
struct Again {
    block: u32;
    call: u32;
    items: Vector<u32>;
}

// Replace the calls of the function with the symbol `own`. Returns whether
// there was one.
export function loopBack(graph: &mut Graph, own: u64): bool {
    let parameters = Vector<u32>.new();
    for (const id of 0..graph.blocks.length) {
        for (const value of &graph.blocks[id].code) {
            // The next round could need what the address of a variable shows.
            if (graph.values[*value].op == Do.Slot) { return false; }
            if (graph.values[*value].op != Do.Parameter) { continue; }
            if (id != 0 || graph.values[*value].number >= ON_STACK as u64) { return false; }
            parameters.push(*value);
        }
    }
    let calls = Vector<Again>.new();
    for (const block of 0..graph.blocks.length as u32) {
        const call = lastCall(graph, block, own) ?? continue;
        const given = &graph.lists[graph.values[call].list];
        let items = Vector<u32>.new();
        for (const parameter of &parameters) {
            const location = graph.values[*parameter].number as u32;
            for (let n: usize = 0; n < given.length; n += 2) { if (given[n] == location) { items.push(given[n + 1]); break; } }
        }
        if (items.length == parameters.length) { calls.push({ block, call, items }); }
    }
    if (calls.isEmpty()) { return false; }

    // The first block only takes the parameters from now on.
    const head = graph.addBlock();
    let rest = graph.blocks[0].clone();
    rest.code.retain((id) => graph.values[*id].op != Do.Parameter);
    for (const id of &rest.code) { graph.values[*id].block = head; }
    for (const next of [rest.yes, rest.no]) {
        if (rest.end != End.Jump && rest.end != End.Branch) { break; }
        for (const from of graph.blocks[next].from.iterateMut()) { if (*from == 0) { *from = head; } }
    }
    graph.blocks[0] = Block { code: parameters.clone(), from: Vector.new(), end: End.None, test: 0, yes: 0, no: 0, list: 0 };
    graph.jump(0, head);
    graph.blocks[head] = rest;

    let map = Vector.filled(0 as u32, graph.values.length);
    let choices = Vector<u32>.new();
    for (const parameter of &parameters) {
        const value = graph.values[*parameter];
        const choice = graph.create(Value { ...NOTHING, op: Do.Phi, type: value.type, size: value.size, isSigned: value.isSigned, node: value.node, block: head });
        map[*parameter] = choice;
        choices.push(choice);
    }
    graph.rename(&map);
    let from: Vector<u32> = Vector.of([0]);
    let lists = parameters.iterate().map((id) => Vector.of([*id])).collect();
    for (const again of &calls) {
        const at = again.block == 0 ? head : again.block;
        from.push(at);
        for (const n of 0..lists.length) { lists[n].push(renamed(&map, again.items[n])); }
        const (end, next) = (graph.blocks[at].end, graph.blocks[at].yes);
        if (end == End.Jump) { disconnect(graph, at, next); }
        const code = &mut graph.blocks[at].code;
        code.truncate(code.iterate().findIndex((id) => *id == again.call)!);
        graph.blocks[at].list = 0;
        graph.jump(at, head);
    }
    for (const n of 0..choices.length) { graph.values[choices[n]].list = graph.addList(lists[n].clone()); }
    choices.append(&graph.blocks[head].code);
    graph.blocks[head].code = choices;
    graph.blocks[head].from = from;
    return true;
}

// The call to `own` that ends a block, if its result is all that the function
// returns afterwards.
function lastCall(graph: &Graph, id: u32, own: u64): u32 | null {
    const block = &graph.blocks[id];
    let at = block.code.length;
    while (at > 0 && graph.values[block.code[at - 1]].op == Do.Result) { at -= 1; }
    if (at == 0) { return null; }
    const call = block.code[at - 1];
    if (graph.values[call].op != Do.Call || graph.values[call].number != own) { return null; }
    let last = block;
    let way: usize = 0;
    if (block.end == End.Jump) {
        // Other ways to the end of the function can come together there.
        last = &graph.blocks[block.yes];
        way = last.from.iterate().findIndex((from) => *from == id)?;
        if (last.code.iterate().some((value) => graph.values[*value].op != Do.Phi)) { return null; }
    }
    if (last.end != End.Return) { return null; }
    const given = &graph.lists[last.list];
    for (let n: usize = 0; n < given.length; n += 2) {
        let value = graph.values[given[n + 1]];
        if (block.end == End.Jump && value.op == Do.Phi && value.block == block.yes) { value = graph.values[graph.lists[value.list][way]]; }
        if (value.op != Do.Result || value.a != call || value.number != given[n] as u64) { return null; }
    }
    return call;
}
