// Removes writes to memory that nobody sees.
import { Do, End, Graph, isCall, Paths, Value } from "./graph.dm";
import { sharedSlots } from "./simplify.dm";

// Places that are remembered at once.
const MOST_KNOWN: usize = 32;
const SLOT: u64 = 1 << 32;

// Bytes that something overwrites later, before anybody reads them.
struct Range {
    base: u64;
    first: u64;
    end: u64;
}

struct Remover {
    graph: &mut Graph;
    isShared: Vector<bool>;
    // Slots that somebody reads after the current place.
    isRead: Vector<bool>;
    later: Vector<Range>;
    isChanged: bool;
}

export function removeStores(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    const isShared = sharedSlots(graph);
    const needs = slotsRead(graph, &paths);
    let work = Remover { graph: graph, isShared: isShared, isRead: Vector.new(), later: Vector.new(), isChanged: false };
    for (const block of &paths.order) { work.visit(*block, &needs); }
    return work.isChanged;
}

// The slot that an access starts at.
function slotOf(graph: &Graph, address: u32): u32 | null {
    const value = graph.values[address];
    return value.op == Do.Slot ? Some(value.a) : null;
}

// What an instruction reads from memory: an address, or 0.
function sourceOf(value: Value): u32 { return match (value.op) { Load => value.a, Copy => value.b, _ => 0 }; }

// The slots that somebody reads after the start of each block.
function slotsRead(graph: &Graph, paths: &Paths): Vector<Vector<bool>> {
    let out = Vector<Vector<bool>>.new();
    for (const _ of 0..graph.blocks.length) { out.push(Vector.filled(false, graph.slots.length)); }
    for (const block of &paths.order) {
        for (const id of &graph.blocks[*block].code) {
            const from = sourceOf(graph.values[*id]);
            if (from == 0) { continue; }
            if (slotOf(graph, from) is Some(slot)) { out[*block][slot] = true; }
        }
    }
    let isOpen = true;
    while (isOpen) {
        isOpen = false;
        for (let n = paths.order.length; n > 0; n -= 1) {
            const id = paths.order[n - 1];
            const block = &graph.blocks[id];
            const count = match (block.end) { Jump => 1, Branch => 2, _ => 0 };
            for (const way of 0..count) {
                const next = way == 0 ? block.yes : block.no;
                for (const slot of 0..graph.slots.length) {
                    if (!out[next][slot] || out[id][slot]) { continue; }
                    out[id][slot] = true;
                    isOpen = true;
                }
            }
        }
    }
    return out;
}

extend Remover {
    private function visit(self: &mut Remover, block: u32, needs: &Vector<Vector<bool>>): void {
        const (end, yes, no) = (self.graph.blocks[block].end, self.graph.blocks[block].yes, self.graph.blocks[block].no);
        self.later.clear();
        self.isRead = end == End.Jump || end == End.Branch ? needs[yes].clone() : Vector.filled(false, self.graph.slots.length);
        if (end == End.Branch) { for (const n of 0..self.isRead.length) { if (needs[no][n]) { self.isRead[n] = true; } } }
        for (let n = self.graph.blocks[block].code.length; n > 0; n -= 1) {
            const id = self.graph.blocks[block].code[n - 1];
            const value = self.graph.values[id];
            if (value.isVolatile || isCall(value.op) || value.op == Do.Atomic || value.op == Do.Fence) {
                self.keepPrivate();
                if (value.op == Do.Load) { self.read(value.a, value.number, value.size as u64); }
                continue;
            }
            match (value.op) {
                Store | Copy | Clear => {
                    const (base, first, size) = self.target(value);
                    if (self.isLost(value, base, first, size)) {
                        self.graph.values[id].op = Do.Nothing;
                        self.isChanged = true;
                        continue;
                    }
                    if (self.later.length >= MOST_KNOWN) { self.later.removeAt(0); }
                    self.later.push(Range { base: base, first: first, end: first.wrappingAdd(size) });
                    if (value.op == Do.Copy) { self.read(value.b, 0, value.number); }
                },
                Load => { self.read(value.a, value.number, value.size as u64); },
                // Whoever handles a failure can look at memory.
                TrapIf | TrapIndex | Trap | AddChecked | SubtractChecked | MultiplyChecked => { self.keepPrivate(); },
                _ => {},
            }
        }
        const values = &self.graph.values;
        self.graph.blocks[block].code.retain((id) => values[*id].op != Do.Nothing);
    }

    // What an address counts from, and how far it is from there.
    private function baseOf(self: &Remover, address: u32): (u64, u64) {
        return match (slotOf(&*self.graph, address)) { Some(slot) => (SLOT | slot as u64, self.graph.values[address].number), None => (address as u64, 0) };
    }

    private function target(self: &Remover, value: Value): (u64, u64, u64) {
        const (base, start) = self.baseOf(value.a);
        return value.op == Do.Store ? (base, start.wrappingAdd(value.number), value.size as u64) : (base, start, value.number);
    }

    private function isPrivate(self: &Remover, base: u64): bool { return (base & SLOT) != 0 && !self.isShared[(base & 0xFFFFFFFF) as u32]; }

    private function isLost(self: &Remover, value: Value, base: u64, first: u64, size: u64): bool {
        if (self.isPrivate(base) && !self.isRead[(base & 0xFFFFFFFF) as u32]) { return true; }
        return self.later.iterate().some((range) => range.base == base && range.first <= first && first.wrappingAdd(size) <= range.end);
    }

    // Others can read everything whose address they know.
    private function keepPrivate(self: &mut Remover): void {
        const shared = &self.isShared;
        self.later.retain((range) => (range.base & SLOT) != 0 && !shared[(range.base & 0xFFFFFFFF) as u32]);
    }

    private function read(self: &mut Remover, address: u32, offset: u64, size: u64): void {
        const (base, start) = self.baseOf(address);
        const first = start.wrappingAdd(offset);
        if ((base & SLOT) != 0) { self.isRead[(base & 0xFFFFFFFF) as u32] = true; }
        let kept = Vector<Range>.withCapacity(self.later.length);
        for (const range of &self.later) {
            const isApart = range.base == base ? range.end <= first || first.wrappingAdd(size) <= range.first
                : (range.base & SLOT) != 0 && (base & SLOT) != 0 || self.isPrivate(range.base) || self.isPrivate(base);
            if (isApart) { kept.push(*range); }
        }
        self.later = kept;
    }
}
