// Joins two tests that lead to the same place.
//
// `a.compare(b) > 0` asks whether `a` is less than `b`, and then whether it is
// more. If less and equal both lead to one place, a single question is enough.
// The same goes for `c >= 'a' && c <= 'z'`, where a difference answers both.
import { conditionFrom, Do, End, Graph, isPure, NOTHING, sizeOfType, Type, Value } from "./graph.dm";
import { disconnect } from "./flow.dm";
import { Condition, opposite } from "./machine.dm";

// What the second test may compute before, because that happens always then.
const MOST_WORK: usize = 2;

// Whether two numbers are in an order: the first one is less, equal, or more.
const LESS: u32 = 1;
const EQUAL: u32 = 2;
const MORE: u32 = 4;

// Returns whether anything changed. Ranges hide from other steps what a number
// can be, so they come last.
export function joinTests(graph: &mut Graph, hasRanges: bool): bool {
    let isChanged = false;
    for (const id of 0..graph.blocks.length as u32) {
        while (graph.blocks[id].end == End.Branch && (join(graph, id, true, hasRanges) || join(graph, id, false, hasRanges))) { isChanged = true; }
        if (hasRanges && chooseRanges(graph, id)) { isChanged = true; }
    }
    return isChanged;
}

function join(graph: &mut Graph, id: u32, isYes: bool, hasRanges: bool): bool {
    const first = &graph.blocks[id];
    const (end, next) = isYes ? (first.yes, first.no) : (first.no, first.yes);
    const second = &graph.blocks[next];
    if (next == end || next == id || second.from.length != 1 || second.end != End.Branch || second.yes == second.no) { return false; }
    if (second.yes != end && second.no != end) { return false; }
    const isSecondYes = second.yes == end;
    const other = isSecondYes ? second.no : second.yes;
    let work: usize = 0;
    for (const own of &second.code) {
        const op = graph.values[*own].op;
        if (!isPure(op)) { return false; }
        if (*own != second.test && op != Do.Constant) { work += 1; }
    }
    if (work > MOST_WORK) { return false; }
    // Nobody there may ask which way it was.
    const from = &graph.blocks[end].from;
    const (one, two) = (from.iterate().findIndex((block) => *block == id) ?? return false, from.iterate().findIndex((block) => *block == next) ?? return false);
    for (const own of &graph.blocks[end].code) {
        const value = graph.values[*own];
        if (value.op == Do.Phi && graph.lists[value.list][one] != graph.lists[value.list][two]) { return false; }
    }
    const (firstTest, secondTest) = (graph.values[first.test], graph.values[second.test]);
    if (firstTest.op != Do.Compare || secondTest.op != Do.Compare || firstTest.size != secondTest.size) { return false; }
    const (left, right) = (leading(firstTest, isYes), leading(secondTest, isSecondYes));
    const both = joined(left, right);
    const range = both == null && hasRanges ? rangeOf(graph, left, right) : null;
    if (both == null && range == null) { return false; }

    const code = graph.blocks[next].code.clone();
    for (const own of &code) { graph.values[*own].block = id; }
    graph.blocks[id].code.append(&code);
    let test: u32 = 0;
    if (both != null) { test = graph.append(id, both!); } else {
        const (low, count) = range!;
        const type = firstTest.size == 8 ? Type.Long : Type.Short;
        const start = graph.append(id, Value { ...NOTHING, op: Do.Constant, type: type, number: low });
        const size = graph.append(id, Value { ...NOTHING, op: Do.Constant, type: type, number: count });
        const distance = graph.append(id, Value { ...NOTHING, op: Do.Subtract, type: type, a: left.a, b: start });
        test = graph.append(id, Value { ...left, kind: Condition.AboveEqual as u8, a: distance, b: size });
    }
    disconnect(graph, next, end);
    for (const before of graph.blocks[other].from.iterateMut()) { if (*before == next) { *before = id; } }
    graph.branch(id, test, end, other);
    const empty = &mut graph.blocks[next];
    empty.end = End.None;
    empty.code.clear();
    empty.from.clear();
    return true;
}

// The same for answers that became values: `isLow ? isHigh : 0` and
// `isLow ? 1 : isHigh`.
function chooseRanges(graph: &mut Graph, block: u32): bool {
    let isChanged = false;
    let code = Vector<u32>.new();
    for (const id of graph.blocks[block].code.clone().intoIterator()) {
        const value = graph.values[id];
        if (valueRange(graph, value) is Some((number, low, count, isInside))) {
            const type = graph.values[number].type;
            const start = graph.create(Value { ...NOTHING, op: Do.Constant, type: type, number: low, block: block });
            const end = graph.create(Value { ...NOTHING, op: Do.Constant, type: type, number: count, block: block });
            const distance = graph.create(Value { ...NOTHING, op: Do.Subtract, type: type, a: number, b: start, block: block });
            const condition = isInside ? Condition.Below : Condition.AboveEqual;
            graph.values[id] = Value { ...NOTHING, op: Do.Compare, type: Type.Short, kind: condition as u8, size: sizeOfType(type), a: distance, b: end, block: block };
            code.append(&[start, end, distance]);
            isChanged = true;
        }
        code.push(id);
    }
    graph.blocks[block].code = code;
    return isChanged;
}

// The number, the start and the size of a range, and whether the answer is true
// inside of it.
function valueRange(graph: &Graph, value: Value): (u32, u64, u64, bool) | null {
    if (value.type != Type.Short) { return null; }
    const isNumber = (id: u32, number: u64): bool => graph.values[id].op == Do.Constant && graph.values[id].number == number;
    const (left, right, isInside) = match (value.op) {
        And => (value.a, value.b, true),
        Or => (value.a, value.b, false),
        Choose if (isNumber(value.c, 0)) => (value.a, value.b, true),
        Choose if (isNumber(value.b, 1)) => (value.a, value.c, false),
        _ => { return null; },
    };
    const (one, two) = (graph.values[left], graph.values[right]);
    if (one.op != Do.Compare || two.op != Do.Compare || one.size != two.size || one.size != sizeOfType(graph.values[one.a].type)) { return null; }
    const (low, count) = rangeOf(graph, leading(one, !isInside), leading(two, !isInside)) ?? return null;
    return Some((one.a, low, count, isInside));
}

// The comparison that is true where a test leads to one of its ways.
function leading(test: Value, isYes: bool): Value { return isYes ? test : Value { ...test, kind: opposite(conditionFrom(test.kind)) as u8 }; }

// One comparison for two about the same numbers.
function joined(left: Value, right: Value): Value | null {
    const isSame = left.a == right.a && left.b == right.b;
    if (!isSame && (left.a != right.b || left.b != right.a)) { return null; }
    const (one, isOneSigned) = orderOf(conditionFrom(left.kind)) ?? return null;
    const (given, isTwoSigned) = orderOf(conditionFrom(right.kind)) ?? return null;
    const two = isSame ? given : given & EQUAL | (given & LESS) << 2 | (given & MORE) >> 2;
    // Equal means the same with and without a sign.
    const isPlain = (order: u32): bool => order == EQUAL || order == LESS + MORE;
    if (!isPlain(one) && !isPlain(two) && isOneSigned != isTwoSigned) { return null; }
    const isSigned = isPlain(one) ? isTwoSigned : isOneSigned;
    const condition = match (one | two) {
        1 => isSigned ? Condition.Less : Condition.Below,
        2 => Condition.Equal,
        3 => isSigned ? Condition.LessEqual : Condition.BelowEqual,
        4 => isSigned ? Condition.Greater : Condition.Above,
        5 => Condition.NotEqual,
        6 => isSigned ? Condition.GreaterEqual : Condition.AboveEqual,
        _ => { return null; },
    };
    return Some(Value { ...left, kind: condition as u8 });
}

// The orders for which a condition holds, and whether signs matter.
function orderOf(condition: Condition): (u32, bool) | null {
    return match (condition) {
        Equal => Some((EQUAL, true)),
        NotEqual => Some((LESS + MORE, true)),
        Less => Some((LESS, true)),
        LessEqual => Some((LESS + EQUAL, true)),
        Greater => Some((MORE, true)),
        GreaterEqual => Some((MORE + EQUAL, true)),
        Below => Some((LESS, false)),
        BelowEqual => Some((LESS + EQUAL, false)),
        Above => Some((MORE, false)),
        AboveEqual => Some((MORE + EQUAL, false)),
        _ => null,
    };
}

// Both tests find numbers outside of a range. Returns its start and its size.
function rangeOf(graph: &Graph, left: Value, right: Value): (u64, u64) | null {
    if (left.a != right.a || graph.values[left.b].op != Do.Constant || graph.values[right.b].op != Do.Constant) { return null; }
    const isBelow = (value: Value): bool => [Condition.Less, Condition.Below].contains(&conditionFrom(value.kind));
    const (low, high) = isBelow(left) ? (left, right) : (right, left);
    const isSigned = conditionFrom(low.kind) == Condition.Less;
    if (!isBelow(low) || conditionFrom(high.kind) != (isSigned ? Condition.GreaterEqual : Condition.AboveEqual)) { return null; }
    const (first, end) = (graph.values[low.b].number, graph.values[high.b].number);
    // Small ones are the same with and without a sign.
    return first < end && end < 1 << 31 ? Some((first, end - first)) : null;
}
