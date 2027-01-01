// Looks for mistakes of the optimizer in a finished graph.
//
// Every value has to exist before something uses it, on every way through the
// function. A step that moves code can get this wrong, and the program would
// then read whatever a register held before.
import { Do, End, Graph, isFixed, Paths, Type } from "./graph.dm";

// What is wrong with a graph, if anything.
export function findMistake(graph: &Graph): String | null {
    const paths = Paths.new(graph);
    // Where each value is in its block, from 1.
    let places = Vector.filled(0 as u32, graph.values.length);
    for (const block of &paths.order) {
        for (const n of 0..graph.blocks[*block].code.length) {
            const id = graph.blocks[*block].code[n];
            if (places[id] != 0) { return Some(`value ${id} is there twice`); }
            if (graph.values[id].block != *block) { return Some(`value ${id} is in block ${*block} and not in ${graph.values[id].block}`); }
            places[id] = n as u32 + 1;
        }
    }
    // Whether a value exists at a place of a block.
    const exists = (id: u32, block: u32, at: u32): bool => {
        const value = graph.values[id];
        if (places[id] == 0 || value.type == Type.None) { return false; }
        return value.block == block ? places[id] < at : paths.dominates(value.block, block);
    };
    const END: u32 = 0xFFFFFFFF;
    let inputs = Vector<u32>.new();
    for (const id of &paths.order) {
        const block = &graph.blocks[*id];
        let isStart = true;
        for (const own of &block.code) {
            const value = graph.values[*own];
            if (value.op == Do.Phi) {
                const list = &graph.lists[value.list];
                if (!isStart || list.length != block.from.length) { return Some(`choice ${*own} does not fit block ${*id}`); }
                for (const n of 0..list.length) {
                    if (paths.isReached(block.from[n]) && !exists(list[n], block.from[n], END)) { return Some(`choice ${*own} takes ${list[n]}, which block ${block.from[n]} does not have`); }
                }
                continue;
            }
            if (!isFixed(value.op)) { isStart = false; }
            if (value.op == Do.Result) {
                if (places[value.a] == 0 || graph.values[value.a].block != *id) { return Some(`result ${*own} is not behind its call`); }
                continue;
            }
            graph.inputs(*own, &mut inputs);
            for (const input of &inputs) { if (!exists(*input, *id, places[*own])) { return Some(`value ${*own} uses ${*input} before it exists`); } }
        }
        if (block.end == End.Branch && !exists(block.test, *id, END)) { return Some(`block ${*id} tests ${block.test}, which it does not have`); }
        if (block.list == 0) { continue; }
        const list = &graph.lists[block.list];
        for (let n: usize = 1; n < list.length; n += 2) { if (!exists(list[n], *id, END)) { return Some(`block ${*id} returns ${list[n]}, which it does not have`); } }
    }
    return null;
}
