// Takes values apart that hold two parts in one register.
//
// A function that returns `u32 | null` puts the tag and the number into one
// register. When its code becomes a part of the caller, the ways through it
// come together in a `Phi` of such pairs, and the caller takes the pair apart
// again. With a `Phi` for each part, nothing needs to be put together, and
// the tag can decide where each way goes on.
import { Do, Graph, NOTHING, Type, Value } from "./graph.dm";

// A `Phi` and the number of bits of its lower part.
struct Pair {
    id: u32;
    bits: u32;
}

// Split what comes together as a pair and is used in parts. Returns whether
// anything changed, and `tidy` removes what is left of the pairs.
export function splitPairs(graph: &mut Graph): bool {
    const isParted = partedPhis(graph);
    let pairs = Vector<Pair>.new();
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            if (graph.values[*id].op != Do.Phi) { break; }
            if (!isParted[*id]) { continue; }
            const list = &graph.lists[graph.values[*id].list];
            const bits = list.iterate().filterMap((item) => cutOf(graph, *item)).next() ?? continue;
            if (list.iterate().every((item) => *item == *id || fits(graph, *item, bits))) { pairs.push({ id: *id, bits }); }
        }
    }
    for (const pair of &pairs) { splitOne(graph, pair.id, pair.bits); }
    return !pairs.isEmpty();
}

// Every `Phi` of which something uses only a part.
function partedPhis(graph: &Graph): Vector<bool> {
    let out = Vector.filled(false, graph.values.length);
    let open = Vector<u32>.new();
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            const value = graph.values[*id];
            const isPart = match (value.op) {
                Narrow | Extend => true,
                ShiftRightUnsigned | And => graph.values[value.b].op == Do.Constant,
                _ => false,
            };
            if (isPart && graph.values[value.a].op == Do.Phi && !out[value.a]) { out[value.a] = true; open.push(value.a); }
        }
    }
    while (open.pop() is Some(id)) {
        for (const item of &graph.lists[graph.values[id].list]) {
            if (graph.values[*item].op == Do.Phi && !out[*item]) { out[*item] = true; open.push(*item); }
        }
    }
    return out;
}

// For `high << bits | low`, how many bits `low` has.
function cutOf(graph: &Graph, id: u32): u32 | null {
    const value = graph.values[id];
    if (value.op != Do.Or) { return null; }
    const shifted = graph.values[value.a].op == Do.ShiftLeft ? graph.values[value.a] : graph.values[value.b];
    if (shifted.op != Do.ShiftLeft || graph.values[shifted.b].op != Do.Constant) { return null; }
    const bits = graph.values[shifted.b].number as u32;
    const low = graph.values[value.a].op == Do.ShiftLeft ? value.b : value.a;
    return (bits == 8 || bits == 16 || bits == 32) && isBelow(graph, low, bits, 2) ? Some(bits) : null;
}

// Whether a value can be split after some bits.
function fits(graph: &Graph, id: u32, bits: u32): bool {
    return graph.values[id].op == Do.Constant || cutOf(graph, id) == bits || isBelow(graph, id, bits, 2);
}

// Whether only the lower bits of a value can be set.
function isBelow(graph: &Graph, id: u32, bits: u32, depth: u32): bool {
    const value = graph.values[id];
    return match (value.op) {
        Constant => value.number >> bits == 0,
        Compare | CompareFloats => true,
        Load | Extend => !value.isSigned && value.size as u32 * 8 <= bits,
        And => graph.values[value.b].op == Do.Constant && graph.values[value.b].number >> bits == 0,
        Choose => depth > 0 && isBelow(graph, value.b, bits, depth - 1) && isBelow(graph, value.c, bits, depth - 1),
        Phi => depth > 0 && graph.lists[value.list].iterate().every((item) => *item == id || isBelow(graph, *item, bits, depth - 1)),
        _ => false,
    };
}

function splitOne(graph: &mut Graph, id: u32, bits: u32): void {
    const value = graph.values[id];
    const given = graph.lists[value.list].clone();
    const part = Value { ...NOTHING, op: Do.Phi, type: value.type, node: value.node, block: value.block };
    const (high, low) = (graph.create(part), graph.create(part));
    let (highs, lows) = (Vector<u32>.new(), Vector<u32>.new());
    for (const item of &given) {
        const own = graph.values[*item];
        if (*item == id) {
            highs.push(high);
            lows.push(low);
        } else if (own.op == Do.Constant) {
            highs.push(constant(graph, value.type, own.number >> bits));
            lows.push(constant(graph, value.type, own.number & ((1 as u64 << bits) - 1)));
        } else if (cutOf(graph, *item) == bits) {
            const (above, below) = graph.values[own.a].op == Do.ShiftLeft ? (own.a, own.b) : (own.b, own.a);
            highs.push(graph.values[above].a);
            lows.push(below);
        } else {
            highs.push(constant(graph, value.type, 0));
            lows.push(*item);
        }
    }
    graph.values[high].list = graph.addList(highs);
    graph.values[low].list = graph.addList(lows);
    // Everything else sees the pair as before, behind the last `Phi`.
    const count = graph.create(Value { ...NOTHING, op: Do.Constant, type: Type.Short, number: bits as u64, block: value.block });
    const shifted = graph.create(Value { ...NOTHING, op: Do.ShiftLeft, type: value.type, a: high, b: count, node: value.node, block: value.block });
    graph.values[id] = Value { ...NOTHING, op: Do.Or, type: value.type, a: shifted, b: low, node: value.node, block: value.block };
    let code = Vector<u32>.of([high, low]);
    for (const other of &graph.blocks[value.block].code) { if (graph.values[*other].op == Do.Phi) { code.push(*other); } }
    for (const other of [count, shifted, id]) { code.push(other); }
    for (const other of &graph.blocks[value.block].code) { if (graph.values[*other].op != Do.Phi && *other != id) { code.push(*other); } }
    graph.blocks[value.block].code = code;
}

// A number at the end of the first block, where every other block sees it.
function constant(graph: &mut Graph, type: Type, number: u64): u32 {
    return graph.append(0, Value { ...NOTHING, op: Do.Constant, type, number });
}
