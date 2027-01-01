// Makes copies of functions for the functions that they get.
//
// Sorting with a comparison calls it through a pointer, because the code is
// the same for every comparison. A copy for one of them can call it directly,
// or put its code in place. This also works for functions that call
// themselves, which inlining leaves alone.
import { Compiler } from "./compiler.dm";
import { compact } from "./flow.dm";
import { Do, Graph, NOTHING, Type, Value } from "./graph.dm";
import { isFunction } from "./inline.dm";
import { Lent } from "./share.dm";
import { tidy } from "./simplify.dm";
import { Symbol, symbolKey } from "./units.dm";
import { parallelMap } from "std/thread";

// Functions with more weight stay alone.
const LARGEST: usize = 1500;
// Copies may be this heavy together, compared with the program.
const SHARE: usize = 4;
const LEAST: usize = 20000;

// A copy to make: of which graph, where it gets which functions, and the
// symbol that it has.
struct Wanted {
    place: u32;
    given: Vector<(u32, u64)>;
    key: u64;
}

// Adds copies to the graphs of a program. The result tells for each copy which
// function it is from.
export function specialize(graphs: &mut Vector<Graph>, places: &mut Map<u64, u32>, compiler: &Compiler): Vector<u64> {
    let origins = Vector<u64>.new();
    const uses = usesOf(graphs, places);
    let weight: usize = 0;
    for (const graph of &*graphs) { weight += graph.weight(); }
    let left = (weight / SHARE).max(LEAST);
    // Copies that exist, by the function and what it gets.
    let known = Map<String, u64>.new();
    let first: usize = 0;
    // A copy can need further copies.
    while (first < graphs.length) {
        const last = graphs.length;
        let wanted = Vector<Wanted>.new();
        for (const n of first..last) {
            for (const block of 0..graphs[n].blocks.length) {
                for (const k of 0..graphs[n].blocks[block].code.length) {
                    const id = graphs[n].blocks[block].code[k];
                    const value = graphs[n].values[id];
                    if (value.op != Do.Call || value.number >> 32 != Symbol.Function as u64) { continue; }
                    const place = *(places.get(&value.number) ?? continue);
                    if (uses[place].isEmpty()) { continue; }
                    const given = givenTo(&graphs[n], value, &uses[place]);
                    if (given.isEmpty()) { continue; }
                    let name = `${value.number}`;
                    for (const (location, key) of &given) { name.push(&` ${location} ${key}`); }
                    const old = known.get(&name);
                    if (old != null) { graphs[n].values[id].number = *old!; continue; }
                    const size = graphs[place].weight();
                    if (size > LARGEST || size > left) { continue; }
                    left -= size;
                    const key = symbolKey(Symbol.Copy, origins.length as u32);
                    origins.push(value.number);
                    known.set(name, key);
                    wanted.push(Wanted { place: place, given: given, key: key });
                    graphs[n].values[id].number = key;
                }
            }
        }
        const (shared, lent) = (Lent.new(&*graphs), Lent.new(compiler));
        const copies = parallelMap(&wanted, (item) => {
            let graph = shared.get()[item.place].clone();
            for (const value of graph.values.iterateMut()) {
                if (value.op != Do.Parameter) { continue; }
                const key = find(&item.given, value.number as u32) ?? continue;
                *value = Value { ...NOTHING, op: Do.Address, type: Type.Long, number: key, block: value.block };
            }
            tidy(&mut graph, lent.get());
            compact(&mut graph);
            return graph;
        });
        for (const (n, graph) of copies.intoIterator().enumerate()) {
            places.set(wanted[n].key, graphs.length as u32);
            graphs.push(graph);
        }
        first = last;
    }
    return origins;
}

function find(given: &Vector<(u32, u64)>, location: u32): u64 | null {
    for (const (own, key) of given) { if (*own == location) { return Some(*key); } }
    return null;
}

// Functions that a call passes where they help.
function givenTo(graph: &Graph, call: Value, uses: &Vector<u32>): Vector<(u32, u64)> {
    let out = Vector<(u32, u64)>.new();
    const list = &graph.lists[call.list];
    for (let n: usize = 0; n < list.length; n += 2) {
        const value = graph.values[list[n + 1]];
        if (isFunction(value) && uses.contains(&list[n])) { out.push((list[n], value.number)); }
    }
    return out;
}

// Where each function gets others that it calls, keeps for closures, or passes
// on to functions that do.
function usesOf(graphs: &Vector<Graph>, places: &Map<u64, u32>): Vector<Vector<u32>> {
    let out = Vector<Vector<u32>>.new();
    // Parameters that functions pass on: whose, to whom, and where.
    let passed = Vector<(usize, u32, u32, u32)>.new();
    for (const n of 0..graphs.length) {
        const graph = &graphs[n];
        let used = Vector<u32>.new();
        const note = (used: &mut Vector<u32>, id: u32): void => {
            const value = graph.values[id];
            if (value.op == Do.Parameter && value.type == Type.Long && !used.contains(&(value.number as u32))) { used.push(value.number as u32); }
        };
        for (const block of &graph.blocks) {
            for (const id of &block.code) {
                const value = graph.values[*id];
                match (value.op) {
                    CallPointer => { note(&mut used, value.a); },
                    Store if (graph.values[value.a].op == Do.Slot && value.size == 8) => { note(&mut used, value.b); },
                    Call => {
                        const place = *(places.get(&value.number) ?? continue);
                        const list = &graph.lists[value.list];
                        for (let k: usize = 0; k < list.length; k += 2) {
                            const given = graph.values[list[k + 1]];
                            if (given.op == Do.Parameter && given.type == Type.Long) { passed.push((n, given.number as u32, place, list[k])); }
                        }
                    },
                    _ => {},
                }
            }
        }
        out.push(used);
    }
    let isChanged = true;
    while (isChanged) {
        isChanged = false;
        for (const (from, own, to, location) of &passed) {
            if (!out[*to].contains(location) || out[*from].contains(own)) { continue; }
            out[*from].push(*own);
            isChanged = true;
        }
    }
    return out;
}
