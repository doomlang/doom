// Gives loops over iterators an index.
//
// An iterator holds what is left of a list: a pointer that moves on and a
// length that becomes smaller. Other steps know loops that count up from zero,
// so this finds the length that ends a loop, adds an index, and computes the
// length, the pointers, and other counters from it.
import { conditionFrom, Do, End, Graph, Loops, NOTHING, Paths, Type, Value } from "./graph.dm";
import { entrance } from "./loops.dm";
import { Condition } from "./machine.dm";
import { EXACT } from "./simplify.dm";

// What an instruction can multiply an index with.
const MOST: u64 = 8;

// A `Phi` that grows by the same number in every round.
struct Step {
    phi: u32;
    start: u32;
    by: u64;
}

// Returns whether any loop changed. The test of a loop has to be at its start,
// so this comes before `rotate`.
export function addIndices(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    let isChanged = false;
    for (const n of 0..loops.list.length as u32) { if (rewrite(graph, &loops, n)) { isChanged = true; } }
    return isChanged;
}

function rewrite(graph: &mut Graph, loops: &Loops, loop: u32): bool {
    const header = loops.list[loop].header;
    const block = &graph.blocks[header];
    if (block.end != End.Branch) { return false; }
    // A loop ends when nothing is left.
    const (testId, yes, no) = (block.test, block.yes, block.no);
    const test = graph.values[testId];
    if (test.op != Do.Compare || test.size != 8 || !isNumber(graph, test.b, 0) || graph.values[testId].block != header) { return false; }
    const isEnd = match (conditionFrom(test.kind)) { Equal => true, NotEqual => false, _ => { return false; } };
    const isInside = (other: u32): bool => (other as usize) < loops.of.length && loops.contains(loop, other);
    const (out, on) = isEnd ? (yes, no) : (no, yes);
    if (isInside(out) || !isInside(on)) { return false; }
    const left = graph.values[test.a];
    if (left.op != Do.Phi || left.block != header) { return false; }

    const before = entrance(graph, header, isInside);
    const from = graph.blocks[header].from.clone();
    const entry = from.iterate().findIndex((other) => *other == before) ?? return false;
    let steps = Vector<Step>.new();
    for (const id of &graph.blocks[header].code) {
        if (graph.values[*id].op != Do.Phi) { break; }
        if (stepOf(&*graph, *id, entry) is Some(step)) { steps.push(step); }
    }
    const rest = steps.iterate().find((step) => step.phi == test.a).map((step) => step.clone()) ?? return false;
    if (rest.by != ALL) { return false; }
    // Without a pointer, the loop already has the best form.
    if (!steps.iterate().some((step) => isPointer(graph, step))) { return false; }

    const zero = graph.append(before, number(0));
    const list = graph.addList(Vector.filled(zero, from.length));
    const index = graph.create(Value { ...NOTHING, op: Do.Phi, type: Type.Long, list: list, block: header });
    for (const n of 0..from.length) {
        if (n == entry) { continue; }
        const one = graph.append(from[n], number(1));
        const next = graph.append(from[n], Value { ...NOTHING, op: Do.Add, kind: EXACT, type: Type.Long, a: index, b: one });
        graph.lists[list][n] = next;
    }
    // Everything else follows from it.
    let made = Vector<u32>.new();
    for (const step of &steps) {
        if (step.phi == rest.phi) {
            graph.values[step.phi] = Value { ...NOTHING, op: Do.Subtract, kind: EXACT, type: Type.Long, a: rest.start, b: index, block: header };
        } else if (isPointer(graph, step) || step.by == 1 && isNumber(graph, step.start, 0)) {
            let distance = index;
            if (step.by > 1) {
                const count = graph.create(Value { ...number(step.by.trailingZeros() as u64), type: Type.Short, block: header });
                distance = graph.create(Value { ...NOTHING, op: Do.ShiftLeft, type: Type.Long, a: index, b: count, block: header });
                made.push(count);
                made.push(distance);
            }
            graph.values[step.phi] = Value { ...NOTHING, op: Do.Add, type: Type.Long, a: step.start, b: distance, block: header };
        } else { continue; }
        made.push(step.phi);
    }

    graph.values[testId] = Value { ...test, kind: (isEnd ? Condition.AboveEqual : Condition.Below) as u8, a: index, b: rest.start };
    // The body can compute what only the body needs. At the start of the loop, it
    // would be ready one round too early after `rotate`.
    const isLater = graph.blocks[on].from.length == 1 && !isUsedOutside(graph, &made, loops, loop);
    let (code, body) = (Vector<u32>.from([index]), Vector<u32>.new());
    const old = graph.blocks[header].code.clone();
    for (const id of &old) { if (graph.values[*id].op == Do.Phi) { code.push(*id); } }
    if (isLater) { body.append(&made); } else { code.append(&made); }
    for (const id of &old) { if (graph.values[*id].op != Do.Phi && !made.contains(id)) { code.push(*id); } }
    graph.blocks[header].code = code;
    if (isLater) {
        for (const id of &made) { graph.values[*id].block = on; }
        body.append(&graph.blocks[on].code);
        graph.blocks[on].code = body;
    }
    // Something is left wherever the loop goes on.
    for (const id of &loops.list[loop].blocks) {
        if (*id == header) { continue; }
        const code = graph.blocks[*id].code.clone();
        const kept = code.iterate().filter((id) => {
            const value = graph.values[**id];
            return value.op != Do.TrapIndex || value.b != rest.phi || !isNumber(graph, value.a, 0);
        }).map((id) => *id).collect();
        graph.blocks[*id].code = kept;
    }
    return true;
}

// Whether the start of a loop or anything outside of it uses one of some values.
function isUsedOutside(graph: &Graph, made: &Vector<u32>, loops: &Loops, loop: u32): bool {
    const header = loops.list[loop].header;
    let inputs = Vector<u32>.new();
    for (const n of 0..graph.blocks.length as u32) {
        const block = &graph.blocks[n];
        const isBody = (n as usize) < loops.of.length && loops.contains(loop, n) && n != header;
        for (const id of &block.code) {
            if (made.contains(id)) { continue; }
            const isPhi = graph.values[*id].op == Do.Phi;
            if (isBody && !isPhi) { continue; }
            graph.inputs(*id, &mut inputs);
            for (const k of 0..inputs.length) {
                // A `Phi` uses a value at the end of the block before.
                const isInside = isPhi && isBody && block.from[k] != header;
                if (!isInside && made.contains(&inputs[k])) { return true; }
            }
        }
        if (isBody) { continue; }
        if (made.contains(&block.test)) { return true; }
        const list = &graph.lists[block.list];
        for (let k: usize = 1; k < list.length; k += 2) { if (made.contains(&list[k])) { return true; } }
    }
    return false;
}

const ALL: u64 = 0xFFFFFFFFFFFFFFFF;

function number(value: u64): Value { return { ...NOTHING, op: Do.Constant, type: Type.Long, number: value }; }

function isNumber(graph: &Graph, id: u32, number: u64): bool { return graph.values[id].op == Do.Constant && graph.values[id].number == number; }

function isPointer(graph: &Graph, step: &Step): bool { return step.by <= MOST && step.by.countOnes() == 1 && !isNumber(graph, step.start, 0); }

function stepOf(graph: &Graph, phi: u32, entry: usize): Step | null {
    const value = graph.values[phi];
    if (value.type != Type.Long) { return null; }
    const list = &graph.lists[value.list];
    let by: u64 | null = null;
    for (const n of 0..list.length) {
        if (n == entry) { continue; }
        const next = graph.values[list[n]];
        // A checked one can fail before the list ends.
        if (next.op != Do.Add && next.op != Do.Subtract || next.a != phi || graph.values[next.b].op != Do.Constant) { return null; }
        const distance = graph.values[next.b].number;
        const own = next.op == Do.Add ? distance : (0 as u64).wrappingSub(distance);
        if (by != null && by! != own) { return null; }
        by = own;
    }
    return by == null ? null : Some(Step { phi: phi, start: list[entry], by: by! });
}
