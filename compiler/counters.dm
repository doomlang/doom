// Removes checks from counters that cannot get too large.
//
// A counter with 64 bits that starts small and grows by a few in each step
// needs years until it does not fit any more. Its checks cost time in every
// round, and they keep other steps from changing the loop.
import { Do, Graph, Type, Value } from "./graph.dm";
import { EXACT } from "./simplify.dm";

// A program that adds this much five billion times in a second needs more than
// three years from SMALL to the end of an `i64`.
const MOST: u64 = 8;
const SMALL: u64 = 1 << 62;

export function freeCounters(graph: &mut Graph): bool {
    // Assume that everything stays small, and take back what is wrong.
    let isSmall = graph.values.iterate().map((value) => canStaySmall(graph, *value)).collect();
    let isOpen = true;
    while (isOpen) {
        isOpen = false;
        for (const block of &graph.blocks) {
            for (const id of &block.code) {
                const value = graph.values[*id];
                if (!isSmall[*id]) { continue; }
                const holds = match (value.op) {
                    Phi => graph.lists[value.list].iterate().every((item) => isSmall[*item]),
                    Choose => isSmall[value.b] && isSmall[value.c],
                    Add | AddChecked => isSmall[value.a],
                    _ => true,
                };
                if (!holds) { isSmall[*id] = false; isOpen = true; }
            }
        }
    }
    let isChanged = false;
    for (const n of 0..graph.values.length) {
        const value = graph.values[n];
        if (value.op != Do.AddChecked || !isSmall[n]) { continue; }
        graph.values[n] = Value { ...value, op: Do.Add, kind: EXACT, size: 0, c: 0, number: 0 };
        isChanged = true;
    }
    return isChanged;
}

function canStaySmall(graph: &Graph, value: Value): bool {
    if (value.type != Type.Long) { return false; }
    const other = graph.values[value.b];
    return match (value.op) {
        Phi | Choose => true,
        Add | AddChecked => (value.op == Do.AddChecked || value.kind == EXACT) && other.op == Do.Constant && other.number <= MOST,
        Constant => value.number <= SMALL,
        Extend => value.size <= 4 && !value.isSigned,
        _ => false,
    };
}
