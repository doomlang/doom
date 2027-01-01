// Turns short branches into choices.
//
// A processor guesses where a branch leads, and a wrong guess costs as much as
// a dozen instructions. Where both ways only compute something small, it is
// better to compute both and to choose.
import { Do, End, Graph, isFixed, NOTHING, Type, Value } from "./graph.dm";
import { replace } from "std/memory";

// What both ways together may cost, and how many values may depend on them.
const MOST_WORK: usize = 4;
const MOST_CHOICES: usize = 3;

export function select(graph: &mut Graph): bool {
    let isChanged = false;
    let isOpen = true;
    while (isOpen) {
        isOpen = false;
        for (let id = graph.blocks.length as u32; id > 0; id -= 1) {
            if (graph.blocks[id - 1].end != End.Branch || !join(graph, id - 1)) { continue; }
            isOpen = true;
            isChanged = true;
        }
    }
    return isChanged;
}

// What the code of a block between a branch and its end costs. Returns null if
// it has to stay there.
function costOf(graph: &Graph, block: u32): usize | null {
    const source = &graph.blocks[block];
    if (source.end != End.Jump || source.from.length != 1 || source.yes == block) { return null; }
    let cost: usize = 0;
    for (const id of &source.code) {
        cost += match (graph.values[*id].op) {
            Add | Subtract | And | Or | Xor | ShiftLeft | ShiftRight | ShiftRightUnsigned | Extend | Narrow | Compare | CountBits | SwapBytes => 1,
            Multiply | Choose => 2,
            // Only if it can add zero instead, see `isTotal`.
            AddChecked | SubtractChecked => 2,
            Nothing => 0,
            _ if (isFixed(graph.values[*id].op)) => 0,
            _ => { return null; },
        };
    }
    return Some(cost);
}

// Whether a checked sum is only needed where both ways meet, and the other way
// leaves the number as it was. Then that way can add zero, which always fits.
function isTotal(graph: &Graph, id: u32, end: u32, own: usize, other: usize): bool {
    if (graph.uses()[id] != 1) { return false; }
    return graph.blocks[end].code.iterate().some((item) => {
        const value = graph.values[*item];
        return value.op == Do.Phi && graph.lists[value.list][own] == id && graph.lists[value.list][other] == graph.values[id].a;
    });
}

function join(graph: &mut Graph, block: u32): bool {
    const (test, yes, no) = (graph.blocks[block].test, graph.blocks[block].yes, graph.blocks[block].no);
    if (yes == no) { return false; }
    const (first, second) = (costOf(graph, yes), costOf(graph, no));
    // Where both ways meet, and the blocks that they arrive from
    let (end, left, right) = (no, yes, block);
    let cost: usize = 0;
    if (first != null && second != null && graph.blocks[yes].yes == graph.blocks[no].yes) {
        end = graph.blocks[yes].yes;
        right = no;
        cost = first! + second!;
    } else if (first != null && graph.blocks[yes].yes == no) {
        cost = first!;
    } else if (second != null && graph.blocks[no].yes == yes) {
        (end, left, right) = (yes, block, no);
        cost = second!;
    } else {
        return false;
    }
    if (cost > MOST_WORK) { return false; }
    const one = graph.blocks[end].from.iterate().findIndex((from) => *from == left) ?? return false;
    const other = graph.blocks[end].from.iterate().findIndex((from) => *from == right) ?? return false;
    let choices: usize = 0;
    for (const id of &graph.blocks[end].code) {
        const value = graph.values[*id];
        if (value.op != Do.Phi || graph.lists[value.list][one] == graph.lists[value.list][other]) { continue; }
        if (value.type == Type.Vector) { return false; }
        choices += 1;
    }
    if (choices > MOST_CHOICES) { return false; }
    let totals = Vector<u32>.new();
    for (const side of [left, right]) {
        if (*side == block) { continue; }
        for (const id of &graph.blocks[*side].code) {
            const op = graph.values[*id].op;
            if (op != Do.AddChecked && op != Do.SubtractChecked) { continue; }
            const isLeft = *side == left;
            if (!isTotal(graph, *id, end, isLeft ? one : other, isLeft ? other : one)) { return false; }
            totals.push(*id);
        }
    }

    for (const side of [left, right]) {
        if (*side == block) { continue; }
        for (const id of replace(&mut graph.blocks[*side].code, Vector.new()).intoIterator()) {
            graph.values[id].block = block;
            if (totals.contains(&id)) {
                const value = graph.values[id];
                const type = graph.values[value.b].type;
                const zero = graph.append(block, Value { ...NOTHING, op: Do.Constant, type: type });
                const (yes, no) = *side == left ? (value.b, zero) : (zero, value.b);
                graph.values[id].b = graph.append(block, Value { ...NOTHING, op: Do.Choose, type: type, a: test, b: yes, c: no });
            }
            graph.blocks[block].code.push(id);
        }
        graph.blocks[*side].end = End.None;
        graph.blocks[*side].from.clear();
    }
    for (const n of 0..graph.blocks[end].code.length) {
        const value = graph.values[graph.blocks[end].code[n]];
        if (value.op != Do.Phi) { continue; }
        const (a, b) = (graph.lists[value.list][one], graph.lists[value.list][other]);
        const chosen = a == b || totals.contains(&a) ? a : totals.contains(&b) ? b : graph.append(block, Value { ...NOTHING, op: Do.Choose, type: value.type, a: test, b: a, c: b });
        graph.lists[value.list][one] = chosen;
        graph.lists[value.list].removeAt(other);
    }
    graph.blocks[end].from[one] = block;
    graph.blocks[end].from.removeAt(other);
    graph.blocks[block].test = 0;
    graph.jump(block, end);
    return true;
}
