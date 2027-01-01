// Reads bytes that form one number at once.
//
// Files and networks say in which order the bytes of a number come, so
// programs put it together: `b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24`. Our
// processors read numbers that way themselves, and can turn the order around.
import { Do, Graph, NOTHING, Type, Value } from "./graph.dm";

// No number has more parts.
const MOST: usize = 8;
const DEEPEST: u32 = 12;

// A part of the number: what was read, and where its lowest bit goes.
struct Part {
    id: u32;
    // The address is a sum of up to two values and a distance.
    base: u32;
    index: u32;
    offset: u64;
    size: u64;
    shift: u64;
}

struct Gatherer {
    graph: &mut Graph;
    uses: Vector<u32>;
    parts: Vector<Part>;
}

// Returns whether anything changed. What nobody needs any more stays.
export function gatherLoads(graph: &mut Graph): bool {
    const uses = graph.uses();
    let work = Gatherer { graph: graph, uses: uses, parts: Vector.new() };
    let isChanged = false;
    for (const block of 0..work.graph.blocks.length as u32) {
        // The last operation has all parts, so it comes first.
        let n = work.graph.blocks[block].code.length;
        while (n > 0) {
            n -= 1;
            if (work.gather(block, n)) { isChanged = true; }
        }
    }
    return isChanged;
}

function joins(op: Do): bool { return op == Do.Or || op == Do.Xor || op == Do.Add; }

function writes(op: Do): bool { return match (op) { Store | Copy | Clear | Call | CallPointer | Atomic | Fence => true, _ => false }; }

extend Gatherer {
    private function gather(self: &mut Gatherer, block: u32, at: usize): bool {
        const id = self.graph.blocks[block].code[at];
        const value = self.graph.values[id];
        if (!joins(value.op) || value.type != Type.Short && value.type != Type.Long || self.uses[id] == 0) { return false; }
        self.parts.clear();
        const bits: u64 = value.type == Type.Long ? 64 : 32;
        if (!self.collect(value.a, block, 0, bits, DEEPEST) || !self.collect(value.b, block, 0, bits, DEEPEST)) { return false; }
        self.parts.asMutSlice().sortBy((a, b) => a.offset.compare(&b.offset));
        const first = self.parts[0];
        let size: u64 = 0;
        for (const part of &self.parts) {
            if (part.base != first.base || part.index != first.index || part.offset.wrappingSub(first.offset) != size) { return false; }
            size += part.size;
        }
        if (size != 2 && size != 4 && size != 8) { return false; }
        const isLittle = self.parts.iterate().every((part) => part.shift == part.offset.wrappingSub(first.offset) * 8);
        // Only single bytes can change places.
        const isBig = self.parts.iterate().every((part) => part.size == 1 && part.shift == (size - 1 - part.offset.wrappingSub(first.offset)) * 8);
        if (!isLittle && !isBig || self.isWritten(block, at)) { return false; }
        const read = self.graph.values[first.id];
        const whole = Value { ...NOTHING, op: Do.Load, type: value.type, size: size as u8, a: read.a, number: read.number, node: read.node, block: block };
        if (isLittle) {
            self.graph.values[id] = whole;
        } else {
            const own = self.graph.create(whole);
            self.graph.blocks[block].code.insert(at, own);
            self.graph.values[id] = Value { ...NOTHING, op: Do.SwapBytes, type: value.type, size: size as u8, a: own, block: block };
        }
        return true;
    }

    // Find the parts of a number that count from a bit. Those from a limit on
    // get lost on the way.
    private function collect(self: &mut Gatherer, id: u32, block: u32, shift: u64, limit: u64, depth: u32): bool {
        const value = self.graph.values[id];
        if (depth == 0 || self.parts.length == MOST) { return false; }
        const own = value.type == Type.Long ? limit : limit.min(shift + 32);
        if (value.op == Do.Load) {
            if (value.isVolatile || value.b != 0 || value.block != block || value.isSigned && value.size < 4) { return false; }
            if (value.type != Type.Short && value.type != Type.Long || value.isSigned && value.type == Type.Long && value.size == 4) { return false; }
            const size = value.size as u64;
            if (shift + size * 8 > own) { return false; }
            const (base, index, offset) = self.placeOf(value.a);
            self.parts.push(Part { id: id, base: base, index: index, offset: offset.wrappingAdd(value.number), size: size, shift: shift });
            return true;
        }
        // Others would still need the parts.
        if (self.uses[id] != 1 || value.block != block) { return false; }
        if (joins(value.op)) { return self.collect(value.a, block, shift, own, depth - 1) && self.collect(value.b, block, shift, own, depth - 1); }
        if (value.op == Do.Narrow) { return self.collect(value.a, block, shift, own, depth - 1); }
        if (value.op == Do.Extend) { return !value.isSigned && self.collect(value.a, block, shift, own.min(shift + value.size as u64 * 8), depth - 1); }
        if (value.op != Do.ShiftLeft || self.graph.values[value.b].op != Do.Constant) { return false; }
        const count = self.graph.values[value.b].number;
        return count < 64 && self.collect(value.a, block, shift + count, own, depth - 1);
    }

    private function placeOf(self: &Gatherer, address: u32): (u32, u32, u64) {
        let (base, index, offset) = (address, 0 as u32, 0 as u64);
        const value = self.graph.values[base];
        if (value.op == Do.Add && value.type == Type.Long && self.graph.values[value.b].op != Do.Constant) { (base, index) = (value.a, value.b); }
        for (const _ of 0..4) { if (self.step(base) is Some((next, count))) { base = next; offset = offset.wrappingAdd(count); } }
        for (const _ of 0..4) { if (self.step(index) is Some((next, count))) { index = next; offset = offset.wrappingAdd(count); } }
        return (base, index, offset);
    }

    // What a sum adds a constant to.
    private function step(self: &Gatherer, id: u32): (u32, u64) | null {
        const value = self.graph.values[id];
        if (value.type != Type.Long || value.op != Do.Add && value.op != Do.AddChecked || self.graph.values[value.b].op != Do.Constant) { return null; }
        return Some((value.a, self.graph.values[value.b].number));
    }

    // Whether memory may change between the first part and the number.
    private function isWritten(self: &Gatherer, block: u32, at: usize): bool {
        const code = &self.graph.blocks[block].code;
        let left = self.parts.length;
        let n = at;
        while (n > 0 && left > 0) {
            n -= 1;
            const id = code[n];
            if (writes(self.graph.values[id].op)) { return true; }
            if (self.parts.iterate().some((part) => part.id == id)) { left -= 1; }
        }
        return left > 0;
    }
}
