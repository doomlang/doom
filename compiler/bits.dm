// Finds single instructions for work with bits that programs write as several.
//
// Hashes and ciphers turn numbers around, and take a few bits out of them. The
// language has no operators for that, so it arrives here as shifts.
import { conditionFrom, Do, Graph, NOTHING, Type, Value } from "./graph.dm";
import { Machine, opposite } from "./machine.dm";

struct Bits {
    graph: &mut Graph;
    hasFields: bool;
    uses: Vector<u32>;
    // The block of the values that are looked at, and its code so far
    block: u32;
    code: Vector<u32>;
}

// Returns whether anything changed. What nobody needs any more stays.
export function combineBits(graph: &mut Graph, asm: &dyn Machine): bool {
    const uses = graph.uses();
    let work = Bits { graph: graph, hasFields: asm.takesBits(), uses: uses, block: 0, code: Vector.new() };
    let isChanged = false;
    for (const block of 0..work.graph.blocks.length as u32) {
        work.block = block;
        work.code = Vector.new();
        for (const id of work.graph.blocks[block].code.clone().intoIterator()) {
            if (work.change(id)) { isChanged = true; }
            work.code.push(id);
        }
        work.graph.blocks[block].code = work.code.clone();
    }
    return isChanged;
}

function joins(op: Do): bool { return op == Do.Or || op == Do.Xor || op == Do.Add; }

extend Bits {
    private function change(self: &mut Bits, id: u32): bool {
        const value = self.graph.values[id];
        if (value.type != Type.Short && value.type != Type.Long) { return false; }
        const own = self.rotated(value) ?? self.narrowed(value) ?? self.taken(value) ?? self.chosen(value) ?? self.increased(value) ?? return false;
        self.graph.values[id] = Value { ...own, block: self.block };
        return true;
    }

    private function add(self: &mut Bits, value: Value): u32 {
        const id = self.graph.create(Value { ...value, block: self.block });
        self.code.push(id);
        // Whoever asked for it uses it once.
        self.uses.push(1);
        return id;
    }

    private function numberOf(self: &Bits, id: u32): u64 | null {
        const value = self.graph.values[id];
        return value.op == Do.Constant ? Some(value.number) : null;
    }

    // What `x << a | x >> b` turns around, and how far to the right, if both
    // distances are that many bits together.
    private function turn(self: &Bits, value: Value, bits: u64): (u32, u64) | null {
        if (!joins(value.op)) { return null; }
        const (first, second) = (self.graph.values[value.a], self.graph.values[value.b]);
        const (left, right) = first.op == Do.ShiftLeft ? (first, second) : (second, first);
        if (left.op != Do.ShiftLeft || right.op != Do.ShiftRightUnsigned || left.a != right.a) { return null; }
        const (up, down) = (self.numberOf(left.b) ?? return null, self.numberOf(right.b) ?? return null);
        return up > 0 && down > 0 && up + down == bits ? Some((left.a, down)) : null;
    }

    private function rotated(self: &mut Bits, value: Value): Value | null {
        const (from, count) = self.turn(value, value.type == Type.Long ? 64 : 32) ?? return null;
        return Some(Value { ...NOTHING, op: Do.RotateRight, type: value.type, a: from, number: count });
    }

    // The same for 32 bits of a long number, if only those matter.
    private function narrowed(self: &mut Bits, value: Value): Value | null {
        const isExtend = value.op == Do.Extend && value.type == Type.Long && value.size == 4 && !value.isSigned;
        if (value.op != Do.Narrow && !isExtend) { return null; }
        const inner = self.graph.values[value.a];
        if (inner.type != Type.Long) { return null; }
        const (from, count) = self.turn(inner, 32) ?? return null;
        const source = self.graph.values[from];
        // No other bits may come down from above.
        if ((source.op != Do.Extend && source.op != Do.Load) || source.size != 4 || source.isSigned) { return null; }
        const isShort = source.op == Do.Extend && self.graph.values[source.a].type == Type.Short;
        const short = isShort ? source.a : self.add(Value { ...NOTHING, op: Do.Narrow, type: Type.Short, a: from });
        const turned = Value { ...NOTHING, op: Do.RotateRight, type: Type.Short, a: short, number: count };
        if (!isExtend) { return Some(turned); }
        const own = self.add(turned);
        return Some(Value { ...value, a: own });
    }

    // `x >> a & 255`
    private function taken(self: &mut Bits, value: Value): Value | null {
        if (!self.hasFields) { return null; }
        let count: u64 = 0;
        if (value.op == Do.And) {
            const mask = self.numberOf(value.b) ?? return null;
            if (mask == 0 || (mask & mask.wrappingAdd(1)) != 0) { return null; }
            count = 64 - mask.leadingZeros() as u64;
        } else if (value.op == Do.Extend && !value.isSigned && value.size < 4) {
            count = value.size as u64 * 8;
        } else {
            return null;
        }
        const shift = self.graph.values[value.a];
        if (shift.op != Do.ShiftRightUnsigned || self.graph.values[shift.a].type != shift.type) { return null; }
        const first = self.numberOf(shift.b) ?? return null;
        if (first + count > (shift.type == Type.Long ? 64 : 32)) { return null; }
        return Some(Value { ...NOTHING, op: Do.TakeBits, type: value.type, kind: first as u8, size: shift.type == Type.Long ? 8 : 4, a: shift.a, number: count });
    }

    // `a & b ^ ~a & c` is `(b ^ c) & a ^ c`, and `a & b ^ a & c` is `a & (b ^ c)`.
    private function chosen(self: &mut Bits, value: Value): Value | null {
        if (value.op != Do.Xor && value.op != Do.Or) { return null; }
        const (first, second) = (self.graph.values[value.a], self.graph.values[value.b]);
        if (first.op != Do.And || second.op != Do.And || self.uses[value.a] != 1 || self.uses[value.b] != 1) { return null; }
        for (const (a, b) of [(first.a, first.b), (first.b, first.a)]) {
            for (const (other, c) of [(second.a, second.b), (second.b, second.a)]) {
                if (self.numberOf(*b) != null || self.numberOf(*c) != null) { continue; }
                if (*a == *other) {
                    const both = self.add(Value { ...NOTHING, op: value.op, type: value.type, a: *b, b: *c });
                    return Some(Value { ...NOTHING, op: Do.And, type: value.type, a: both, b: *a });
                }
                const (isFirst, isSecond) = (self.isInverse(*a, *other), self.isInverse(*other, *a));
                if (!isFirst && !isSecond) { continue; }
                // The one that is not turned around decides.
                const (test, yes, no) = isSecond ? (*a, *b, *c) : (*other, *c, *b);
                const both = self.add(Value { ...NOTHING, op: Do.Xor, type: value.type, a: yes, b: no });
                const some = self.add(Value { ...NOTHING, op: Do.And, type: value.type, a: both, b: test });
                return Some(Value { ...NOTHING, op: Do.Xor, type: value.type, a: some, b: no });
            }
        }
        return null;
    }

    // `n + (a < b)` and `a < b ? n + 1 : n`
    private function increased(self: &mut Bits, value: Value): Value | null {
        if (!self.hasFields) { return null; }
        if (value.op == Do.Add) {
            for (const (own, other) of [(value.b, value.a), (value.a, value.b)]) {
                const inner = self.graph.values[*own];
                const isWider = (inner.op == Do.Extend && !inner.isSigned || inner.op == Do.Narrow) && self.uses[*own] == 1;
                const test = isWider ? inner.a : *own;
                if (self.graph.values[test].op != Do.Compare || self.numberOf(*other) != null) { continue; }
                return Some(Value { ...NOTHING, op: Do.Increment, type: value.type, a: test, b: *other });
            }
            return null;
        }
        if (value.op != Do.Choose) { return null; }
        const test = self.graph.values[value.a];
        if (test.op != Do.Compare) { return null; }
        if (self.isNext(value.b, value.c)) { return Some(Value { ...NOTHING, op: Do.Increment, type: value.type, a: value.a, b: value.c }); }
        if (!self.isNext(value.c, value.b)) { return null; }
        const inverse = self.add(Value { ...test, kind: opposite(conditionFrom(test.kind)) as u8 });
        return Some(Value { ...NOTHING, op: Do.Increment, type: value.type, a: inverse, b: value.b });
    }

    // Whether a value is one more than another, and only needed for a choice.
    private function isNext(self: &Bits, id: u32, other: u32): bool {
        const value = self.graph.values[id];
        return value.op == Do.Add && value.a == other && self.uses[id] == 1 && self.numberOf(value.b) == Some(1);
    }

    // Whether the first value has all bits of the second one turned around.
    private function isInverse(self: &Bits, id: u32, other: u32): bool {
        const value = self.graph.values[id];
        const all = self.numberOf(value.b) ?? return false;
        return value.op == Do.Xor && value.a == other && (value.type == Type.Long ? all : all | 0xFFFFFFFF00000000) == 0xFFFFFFFFFFFFFFFF;
    }
}
