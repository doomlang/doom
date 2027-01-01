// Writes constants that are next to each other in memory at once.
//
// A new struct often starts with flags, zeros, and the space between its
// fields. Each of them is a write of its own until here.
import { Do, Graph, NOTHING, Type, Value } from "./graph.dm";
import { replace } from "std/memory";

// A write that can still become a part of another one.
struct Write {
    // Its place in the code, and its value.
    at: usize;
    id: u32;
    first: u64;
    size: u64;
    number: u64;
}

struct Merger {
    graph: &mut Graph;
    // What all waiting writes count their distance from.
    base: u64;
    writes: Vector<Write>;
    constants: Vector<u32>;
}

export function mergeStores(graph: &mut Graph): void {
    let work = Merger { graph: graph, base: 0, writes: Vector.new(), constants: Vector.new() };
    for (const block of 0..work.graph.blocks.length) { work.visit(block); }
    work.constants.append(&work.graph.blocks[0].code);
    work.graph.blocks[0].code = work.constants;
}

extend Merger {
    private function visit(self: &mut Merger, block: usize): void {
        const code = replace(&mut self.graph.blocks[block].code, Vector.new());
        for (const at of 0..code.length) {
            const value = self.graph.values[code[at]];
            match (value.op) {
                Store if (!value.isVolatile && value.c == 0) => { self.store(at, code[at], value); },
                Load if (!value.isVolatile) => {
                    const (base, first) = self.placeOf(value.a, value.number);
                    if (base != self.base || self.meets(first, value.size as u64)) { self.finish(); }
                },
                // Everything else that others could notice comes after the writes.
                Store | Load | Copy | Clear | Call | CallPointer | TrapIf | TrapIndex | Trap | Atomic | Fence => { self.finish(); },
                AddChecked | SubtractChecked | MultiplyChecked => { self.finish(); },
                _ => {},
            }
        }
        self.finish();
        const values = &self.graph.values;
        self.graph.blocks[block].code = code.intoIterator().filter((id) => values[*id].op != Do.Nothing).collect();
    }

    private function constantOf(self: &mut Merger, type: Type, number: u64): u32 {
        for (const id of &self.constants) {
            const value = self.graph.values[*id];
            if (value.type == type && value.number == number) { return *id; }
        }
        const id = self.graph.create(Value { ...NOTHING, op: Do.Constant, type: type, number: number });
        self.constants.push(id);
        return id;
    }

    // What an address counts from, and how far it is from there.
    private function placeOf(self: &Merger, address: u32, number: u64): (u64, u64) {
        const value = self.graph.values[address];
        return value.op == Do.Slot ? (1 << 32 | value.a as u64, value.number.wrappingAdd(number)) : (address as u64, number);
    }

    private function meets(self: &Merger, first: u64, size: u64): bool {
        return self.writes.iterate().some((write) => first.wrappingSub(write.first) < write.size || write.first.wrappingSub(first) < size);
    }

    private function store(self: &mut Merger, at: usize, id: u32, value: Value): void {
        const (base, first) = self.placeOf(value.a, value.number);
        const size = value.size as u64;
        if (base != self.base || self.meets(first, size)) { self.finish(); }
        const given = self.graph.values[value.b];
        if (given.op != Do.Constant && given.op != Do.Float || size > 4 || first > 0xFFFFFFFF) { return; }
        self.base = base;
        const number = given.number & ((1 as u64 << size * 8) - 1);
        self.writes.push(Write { at: at, id: id, first: first, size: size, number: number });
    }

    private function finish(self: &mut Merger): void {
        self.base = 0;
        if (self.writes.length < 2) { self.writes.clear(); return; }
        self.writes.asMutSlice().sortBy((a, b) => a.first.compare(&b.first));
        let first: usize = 0;
        while (first < self.writes.length) { first += self.mergeFrom(first); }
        self.writes.clear();
    }

    // Merge a write with as many of the next ones as possible. Returns how many
    // writes are done.
    private function mergeFrom(self: &mut Merger, first: usize): usize {
        const start = self.writes[first].first;
        let (count, size) = (1 as usize, self.writes[first].size);
        let best: (usize, u64) = (1, size);
        let number = self.writes[first].number;
        let bestNumber = number;
        while (first + count < self.writes.length && size < 8) {
            const next = self.writes[first + count];
            if (next.first != start + size) { break; }
            number |= next.number << size * 8;
            size += next.size;
            count += 1;
            if (size <= 8 && (size & (size - 1)) == 0 && start % size == 0) { best = (count, size); bestNumber = number; }
        }
        const (done, whole) = best;
        if (done == 1) { return 1; }
        // The last of them in the code becomes the whole write.
        let at = first;
        for (const n of first..first + done) { if (self.writes[n].at > self.writes[at].at) { at = n; } }
        const lowest = self.graph.values[self.writes[first].id];
        for (const n of first..first + done) { if (n != at) { self.graph.values[self.writes[n].id].op = Do.Nothing; } }
        const type = whole == 8 ? Type.Long : Type.Short;
        const constant = self.constantOf(type, bestNumber);
        const id = self.writes[at].id;
        self.graph.values[id] = Value { ...self.graph.values[id], a: lowest.a, number: lowest.number, size: whole as u8, b: constant };
        return done;
    }
}
