// Removes checks that follow from how a number came about.
//
// A scan such as `while (end < text.length) { end += 1; }` never leaves the
// text, so `text[..end]` after it has nothing to check. That does not follow
// from one condition, but from all ways that lead to the number: it starts
// small, and only grows while it is less.
import { conditionFrom, Do, End, Graph, isFixed, NOTHING, NOWHERE, Paths, Type, Value } from "./graph.dm";
import { Condition, opposite } from "./machine.dm";
import { EXACT } from "./simplify.dm";

// How many steps back a question may take, how many conditions before a block
// matter, and how many questions one check is worth.
const DEEPEST: u32 = 7;
const FARTHEST: u32 = 24;
const MOST: u32 = 200;

struct Orders {
    graph: &Graph;
    paths: &Paths;
    // What holds in all earlier rounds of a loop
    assumed: Vector<(u32, u32, bool)>;
    left: u32;
}

// Returns whether any check is gone.
export function dropOrderChecks(graph: &mut Graph): bool {
    let answers = Vector<(u32, u32, bool)>.new();
    {
        const paths = Paths.new(graph);
        let orders = Orders { graph: graph, paths: &paths, assumed: Vector.new(), left: 0 };
        for (const block of &paths.order) {
            for (const id of &graph.blocks[*block].code) { if (orders.answer(graph.values[*id], *block) is Some(truth)) { answers.push((*block, *id, truth)); } }
        }
    }
    for (const (block, id, truth) of &answers) {
        const value = graph.values[*id];
        if (value.op == Do.Compare) {
            graph.values[*id] = Value { ...NOTHING, op: Do.Constant, type: Type.Short, number: *truth ? 1 : 0, block: *block };
        } else {
            graph.blocks[*block].code.retain((other) => *other != *id);
        }
    }
    return !answers.isEmpty();
}

extend Orders {
    // The answer of a comparison, or true for an index that is never too large.
    private function answer(self: &mut Orders, value: Value, block: u32): bool | null {
        const isIndex = value.op == Do.TrapIndex;
        if (!isIndex && (value.op != Do.Compare || value.size != 8)) { return null; }
        if (!self.isMade(value.a) && !self.isMade(value.b)) { return null; }
        if (isIndex) { return self.ask(value.a, value.b, true, block) ? Some(true) : null; }
        const (small, large, isStrict) = match (conditionFrom(value.kind)) {
            Below => (value.a, value.b, true),
            BelowEqual => (value.a, value.b, false),
            Above => (value.b, value.a, true),
            AboveEqual => (value.b, value.a, false),
            _ => { return null; },
        };
        if (self.ask(small, large, isStrict, block)) { return Some(true); }
        return self.ask(large, small, !isStrict, block) ? Some(false) : null;
    }

    private function ask(self: &mut Orders, a: u32, b: u32, isStrict: bool, block: u32): bool {
        self.left = MOST;
        self.assumed.clear();
        return self.holds(a, b, isStrict, block, NOWHERE, DEEPEST);
    }

    // Whether the optimizer can look into a value. Conditions about others are
    // known already.
    private function isMade(self: &Orders, id: u32): bool {
        return match (self.graph.values[id].op) {
            Phi | Choose | Add | AddChecked | Subtract | SubtractChecked | And | ShiftRightUnsigned | Divide => true,
            _ => false,
        };
    }

    private function constantOf(self: &Orders, id: u32): u64 | null {
        const value = self.graph.values[id];
        return value.op == Do.Constant ? Some(value.number) : null;
    }

    private function isSame(self: &Orders, a: u32, b: u32): bool {
        return a == b || self.graph.values[a].op == Do.Constant && self.graph.values[b].op == Do.Constant && self.graph.values[a].number == self.graph.values[b].number;
    }

    // Whether a < b, or a <= b, at the end of a block that goes on to another
    // one. Without another one, it is the start of the block.
    private function holds(self: &mut Orders, a: u32, b: u32, isStrict: bool, block: u32, next: u32, depth: u32): bool {
        if (self.isSame(a, b)) { return !isStrict; }
        const (first, second) = (self.constantOf(a), self.constantOf(b));
        if (first != null && second != null) { return first! < second!; }
        if (first == Some(0) && !isStrict) { return true; }
        if (self.assumed.iterate().some((item) => item.0 == a && item.1 == b && (item.2 || !isStrict))) { return true; }
        if (self.left == 0) { return false; }
        self.left -= 1;
        if (self.isKnown(a, b, isStrict, block, next)) { return true; }
        if (depth == 0) { return false; }
        // A loop may also end where both are equal.
        if (isStrict && self.areDifferent(a, b, block, next) && self.holds(a, b, false, block, next, depth - 1)) { return true; }
        return self.fromFirst(a, b, isStrict, block, next, depth - 1) || self.fromSecond(a, b, isStrict, block, next, depth - 1);
    }

    private function fromFirst(self: &mut Orders, a: u32, b: u32, isStrict: bool, block: u32, next: u32, depth: u32): bool {
        const value = self.graph.values[a];
        const count = self.constantOf(value.b);
        match (value.op) {
            Phi => { return self.always(a, b, isStrict, depth); },
            Choose => {
                return (self.says(value.a, true, value.b, b, isStrict) || self.holds(value.b, b, isStrict, block, next, depth))
                    && (self.says(value.a, false, value.c, b, isStrict) || self.holds(value.c, b, isStrict, block, next, depth));
            },
            And | ShiftRightUnsigned => { return self.holds(value.a, b, isStrict, block, next, depth); },
            Divide => { return !value.isSigned && self.holds(value.a, b, isStrict, block, next, depth); },
            _ => {},
        }
        if (isSum(value)) { return count == Some(1) && !isStrict && self.holds(value.a, b, true, block, next, depth); }
        if (isDifference(value)) { return self.holds(value.a, b, isStrict && (count == null || count! == 0), block, next, depth); }
        // One less, where it is not zero.
        if (value.op != Do.Add || value.type != Type.Long || count != Some(0xFFFFFFFFFFFFFFFF)) { return false; }
        return self.isNotZero(value.a, block, next) && self.holds(value.a, b, false, block, next, depth);
    }

    private function fromSecond(self: &mut Orders, a: u32, b: u32, isStrict: bool, block: u32, next: u32, depth: u32): bool {
        const value = self.graph.values[b];
        if (value.op == Do.Phi) { return self.graph.values[a].op != Do.Phi && self.always(a, b, isStrict, depth); }
        if (value.op == Do.Choose) {
            return (self.says(value.a, true, a, value.b, isStrict) || self.holds(a, value.b, isStrict, block, next, depth))
                && (self.says(value.a, false, a, value.c, isStrict) || self.holds(a, value.c, isStrict, block, next, depth));
        }
        if (!isSum(value)) { return false; }
        const isMore = self.constantOf(value.b) is Some(count) && count > 0;
        return self.holds(a, value.a, isStrict && !isMore, block, next, depth) || self.holds(a, value.b, isStrict, block, next, depth);
    }

    // Whether all ways to a choice give a number that is fine. In a loop, this
    // may rely on the rounds before.
    private function always(self: &mut Orders, a: u32, b: u32, isStrict: bool, depth: u32): bool {
        const (first, second) = (self.graph.values[a], self.graph.values[b]);
        const block = first.op == Do.Phi ? first.block : second.block;
        const areBoth = first.op == Do.Phi && second.op == Do.Phi && first.block == second.block;
        const isOuter = (value: Value): bool => isFixed(value.op) || value.block != block && self.paths.dominates(value.block, block);
        if (!areBoth && !isOuter(first.op == Do.Phi ? second : first)) { return first.op == Do.Phi && second.op == Do.Phi && self.alwaysSecond(a, b, isStrict, depth); }
        return self.allWays(a, b, isStrict, block, first.op == Do.Phi, areBoth || first.op != Do.Phi, depth);
    }

    private function alwaysSecond(self: &mut Orders, a: u32, b: u32, isStrict: bool, depth: u32): bool {
        const (first, second) = (self.graph.values[a], self.graph.values[b]);
        if (first.block == second.block || !self.paths.dominates(first.block, second.block)) { return false; }
        return self.allWays(a, b, isStrict, second.block, false, true, depth);
    }

    private function allWays(self: &mut Orders, a: u32, b: u32, isStrict: bool, block: u32, hasFirst: bool, hasSecond: bool, depth: u32): bool {
        self.assumed.push((a, b, isStrict));
        let isFine = true;
        for (const n of 0..self.graph.blocks[block].from.length) {
            const from = self.graph.blocks[block].from[n];
            if (!self.paths.isReached(from)) { continue; }
            const left = hasFirst ? self.graph.lists[self.graph.values[a].list][n] : a;
            const right = hasSecond ? self.graph.lists[self.graph.values[b].list][n] : b;
            if (!self.holds(left, right, isStrict, from, block, depth)) { isFine = false; break; }
        }
        self.assumed.pop();
        return isFine;
    }

    // Look for a condition among those that hold at the end of a block.
    private function some(self: &Orders, block: u32, next: u32, test: (u32, bool) => bool, index: (u32, u32) => bool): bool {
        if (next != NOWHERE) {
            const last = &self.graph.blocks[block];
            if (last.end == End.Branch && last.yes != last.no && test(last.test, last.yes == next)) { return true; }
        }
        let at = block;
        for (const step of 0..FARTHEST) {
            const own = &self.graph.blocks[at];
            if (step > 0 || next != NOWHERE) {
                for (const id of &own.code) {
                    const value = self.graph.values[*id];
                    if (value.op == Do.TrapIf && test(value.a, false) || value.op == Do.TrapIndex && index(value.a, value.b)) { return true; }
                }
            }
            if (own.from.length == 1) {
                const before = &self.graph.blocks[own.from[0]];
                if (before.end == End.Branch && before.yes != before.no && test(before.test, before.yes == at)) { return true; }
            }
            if (at == 0) { return false; }
            at = self.paths.dominator[at];
        }
        return false;
    }

    private function isKnown(self: &Orders, a: u32, b: u32, isStrict: bool, block: u32, next: u32): bool {
        return self.some(block, next, (test, truth) => self.says(test, truth, a, b, isStrict), (index, length) => self.covers(index, length, true, a, b, isStrict));
    }

    private function areDifferent(self: &Orders, a: u32, b: u32, block: u32, next: u32): bool {
        return self.some(block, next, (test, truth) => {
            const value = self.graph.values[test];
            if (value.op != Do.Compare || value.size != 8) { return false; }
            const condition = conditionFrom(value.kind);
            return (truth ? condition : opposite(condition)) == Condition.NotEqual
                && (self.isSame(value.a, a) && self.isSame(value.b, b) || self.isSame(value.a, b) && self.isSame(value.b, a));
        }, (_, _) => false);
    }

    private function isNotZero(self: &Orders, id: u32, block: u32, next: u32): bool {
        return self.some(block, next, (test, truth) => {
            const value = self.graph.values[test];
            if (value.op != Do.Compare || value.size != 8) { return false; }
            const condition = conditionFrom(value.kind);
            const (first, second) = (self.constantOf(value.a), self.constantOf(value.b));
            return match (truth ? condition : opposite(condition)) {
                NotEqual | Above if (value.a == id && second == Some(0)) => true,
                Above => value.a == id,
                Below => value.b == id,
                AboveEqual => value.a == id && second != null && second! > 0,
                BelowEqual => value.b == id && first != null && first! > 0,
                _ => false,
            };
        }, (_, length) => length == id);
    }

    // Whether the outcome of a test means that a < b, or a <= b.
    private function says(self: &Orders, test: u32, truth: bool, a: u32, b: u32, isStrict: bool): bool {
        const value = self.graph.values[test];
        if (value.op == Do.And && truth && value.type == Type.Short && self.isTruth(value.a) && self.isTruth(value.b) || value.op == Do.Or && !truth) {
            return self.says(value.a, truth, a, b, isStrict) || self.says(value.b, truth, a, b, isStrict);
        }
        if (value.op != Do.Compare || value.size != 8) { return false; }
        const condition = conditionFrom(value.kind);
        return match (truth ? condition : opposite(condition)) {
            Below => self.covers(value.a, value.b, true, a, b, isStrict),
            BelowEqual => self.covers(value.a, value.b, false, a, b, isStrict),
            Above => self.covers(value.b, value.a, true, a, b, isStrict),
            AboveEqual => self.covers(value.b, value.a, false, a, b, isStrict),
            Equal => self.covers(value.a, value.b, false, a, b, isStrict) || self.covers(value.b, value.a, false, a, b, isStrict),
            // Everything else is more than zero.
            NotEqual => self.constantOf(value.b) == Some(0) && self.covers(value.b, value.a, true, a, b, isStrict),
            _ => false,
        };
    }

    private function isTruth(self: &Orders, id: u32): bool { return match (self.graph.values[id].op) { Compare | CompareFloats => true, _ => false }; }

    // Whether small < large, or small <= large, means the same for a and b.
    private function covers(self: &Orders, small: u32, large: u32, isLess: bool, a: u32, b: u32, isStrict: bool): bool {
        const compared = (left: u32, right: u32): u32 | null => {
            if (self.isSame(left, right)) { return Some(0); }
            const (one, two) = (self.constantOf(left) ?? return null, self.constantOf(right) ?? return null);
            return one < two ? Some(1) : null;
        };
        const before = compared(a, small) ?? return false;
        const after = compared(large, b) ?? return false;
        return isLess || !isStrict || before + after > 0;
    }
}

// Sums and differences of sizes that never wrap.
function isSum(value: Value): bool {
    return !value.isSigned && value.type == Type.Long && (value.op == Do.AddChecked || value.op == Do.Add && value.kind == EXACT);
}

function isDifference(value: Value): bool {
    return !value.isSigned && value.type == Type.Long && (value.op == Do.SubtractChecked || value.op == Do.Subtract && value.kind == EXACT);
}
