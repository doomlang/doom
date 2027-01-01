// Keeps what a loop already read.
//
// `list.iterate().max()` holds a reference to the largest item so far, and
// compares what is behind it with every other item. That item was read when it
// became the largest, so its value can go from round to round next to the
// reference.
import { Do, Graph, Loops, NOTHING, Paths, Value } from "./graph.dm";
import { entrance } from "./loops.dm";

// How many blocks may choose between references in one round.
const DEEPEST: u32 = 3;

struct Reader {
    graph: &mut Graph;
    header: u32;
    pointer: u32;
    // The access in the loop, and the `Phi` that takes its place
    load: Value;
    value: u32;
    // What is behind other pointers
    known: Map<u32, u32>;
}

// Returns whether any loop changed.
export function keepLoads(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    let isChanged = false;
    for (const n of 0..loops.list.length as u32) {
        const loop = &loops.list[n];
        const isInner = !loops.list.iterate().some((other) => other.parent == n);
        if (isInner && loop.blocks.iterate().every((block) => isQuiet(&*graph, *block)) && rewrite(graph, &paths, &loops, n)) { isChanged = true; }
    }
    return isChanged;
}

// Whether a block leaves memory as it is.
function isQuiet(graph: &Graph, block: u32): bool {
    return graph.blocks[block].code.iterate().every((id) => !writes(graph.values[*id].op));
}

function writes(op: Do): bool { return match (op) { Store | Copy | Clear | Call | CallPointer | Atomic | Fence => true, _ => false }; }

function rewrite(graph: &mut Graph, paths: &Paths, loops: &Loops, loop: u32): bool {
    const header = loops.list[loop].header;
    for (const id of graph.blocks[header].code.clone().intoIterator()) {
        const load = graph.values[id];
        // Nothing that could stop the program comes before it.
        if (load.op == Do.Phi) { continue; }
        if (load.op != Do.Load) {
            if (mayStop(load.op)) { return false; }
            continue;
        }
        const pointer = graph.values[load.a];
        if (load.isVolatile || load.b != 0 || pointer.op != Do.Phi || pointer.block != header) { continue; }
        let reader = Reader { graph: graph, header: header, pointer: load.a, load: load, value: 0, known: Map.new() };
        if (reader.replaceLoad(id, paths, loops, loop)) { return true; }
    }
    return false;
}

function mayStop(op: Do): bool {
    return match (op) { TrapIf | TrapIndex | Trap | AddChecked | SubtractChecked | MultiplyChecked => true, _ => false };
}

extend Reader {
    private function replaceLoad(self: &mut Reader, id: u32, paths: &Paths, loops: &Loops, loop: u32): bool {
        const header = self.header;
        const isInside = (other: u32): bool => (other as usize) < loops.of.length && loops.contains(loop, other);
        const pointers = self.graph.lists[self.graph.values[self.pointer].list].clone();
        const from = self.graph.blocks[header].from.clone();
        // A pointer that changes in every round gives another value each time.
        let isKept = false;
        for (const n of 0..from.length) {
            if (!isInside(from[n])) { continue; }
            if (!self.isKnown(pointers[n], from[n], id, paths, DEEPEST)) { return false; }
            isKept = isKept || self.canStay(pointers[n], DEEPEST);
        }
        if (!isKept) { return false; }
        const before = entrance(self.graph, header, isInside);
        const now = self.graph.blocks[header].from.clone();
        const list = self.graph.addList(Vector.filled(0 as u32, now.length));
        self.value = self.graph.create(Value { ...NOTHING, op: Do.Phi, type: self.load.type, list: list, block: header });
        self.graph.blocks[header].code.insert(0, self.value);
        self.known.set(self.pointer, self.value);
        for (const n of 0..now.length) {
            const pointer = self.graph.lists[self.graph.values[self.pointer].list][n];
            const own = now[n] == before ? self.graph.append(before, Value { ...self.load, a: pointer }) : self.valueOf(pointer);
            self.graph.lists[list][n] = own;
        }
        // Everyone who used the access takes the kept value.
        let map = Vector.filled(0 as u32, self.graph.values.length);
        map[id] = self.value;
        self.graph.blocks[header].code.retain((other) => *other != id);
        self.graph.rename(&map);
        self.replaceLater(paths, isInside);
        return true;
    }

    // What the loop found is often read once more right after it. The loop does
    // not need the pointer if that takes the kept value as well.
    private function replaceLater(self: &mut Reader, paths: &Paths, isInside: (u32) => bool): void {
        for (const block of 0..paths.index.length as u32) {
            if (isInside(block) || !self.graph.blocks[block].from.iterate().some((from) => isInside(*from))) { continue; }
            for (const id of self.graph.blocks[block].code.clone().intoIterator()) {
                const value = self.graph.values[id];
                if (writes(value.op) || mayStop(value.op)) { break; }
                if (!self.isSameAccess(value)) { continue; }
                const own = self.laterValue(value, block, paths, isInside);
                if (own == 0) { continue; }
                let map = Vector.filled(0 as u32, self.graph.values.length);
                map[id] = own;
                self.graph.blocks[block].code.retain((other) => *other != id);
                self.graph.rename(&map);
            }
        }
    }

    private function laterValue(self: &mut Reader, load: Value, block: u32, paths: &Paths, isInside: (u32) => bool): u32 {
        const from = self.graph.blocks[block].from.clone();
        if (from.iterate().every((other) => isInside(*other))) {
            const own = self.keptAt(load.a, from[0], paths);
            if (own != 0 && from.iterate().every((other) => self.keptAt(load.a, *other, paths) == own)) { return own; }
        }
        const pointer = self.graph.values[load.a];
        if (pointer.op != Do.Phi || pointer.block != block) { return 0; }
        const pointers = self.graph.lists[pointer.list].clone();
        let items = Vector<u32>.new();
        for (const n of 0..from.length) { items.push(isInside(from[n]) ? self.keptAt(pointers[n], from[n], paths) : 0); }
        if (items.iterate().filter((item) => **item == 0).count() > 1 || items.iterate().every((item) => *item == 0)) { return 0; }
        for (const n of 0..from.length) {
            if (items[n] != 0) { continue; }
            // Read it on the way that does not come from the loop.
            const edge = self.graph.addBlock();
            self.graph.jump(edge, block);
            self.graph.blocks[edge].from.push(from[n]);
            const before = &mut self.graph.blocks[from[n]];
            if (before.yes == block) { before.yes = edge; } else { before.no = edge; }
            self.graph.blocks[block].from[n] = edge;
            items[n] = self.graph.append(edge, Value { ...load, a: pointers[n] });
        }
        const list = self.graph.addList(items);
        const own = self.graph.create(Value { ...NOTHING, op: Do.Phi, type: load.type, list: list, block: block });
        self.graph.blocks[block].code.insert(0, own);
        return own;
    }

    // The value behind a pointer at the end of a block, if the loop kept it.
    private function keptAt(self: &Reader, pointer: u32, block: u32, paths: &Paths): u32 {
        const own = *(self.known.get(&pointer) ?? return 0);
        const at = self.graph.values[own].block;
        return (at as usize) < paths.index.length && paths.dominates(at, block) ? own : 0;
    }

    private function isSameAccess(self: &Reader, value: Value): bool {
        return value.op == Do.Load && value.size == self.load.size && value.isSigned == self.load.isSigned && value.type == self.load.type
            && value.number == self.load.number && value.b == 0 && !value.isVolatile;
    }

    // Find the value behind a pointer at the end of a block.
    private function isKnown(self: &mut Reader, pointer: u32, block: u32, load: u32, paths: &Paths, depth: u32): bool {
        if (pointer == self.pointer || self.known.has(&pointer)) { return true; }
        for (const other of 0..self.graph.values.length as u32) {
            const value = self.graph.values[other];
            if (value.a != pointer || other == load || !self.isSameAccess(value)) { continue; }
            if (!self.graph.blocks[value.block].code.contains(&other) || !paths.dominates(value.block, block)) { continue; }
            self.known.set(pointer, other);
            return true;
        }
        const choice = self.graph.values[pointer];
        if (depth == 0) { return false; }
        if (choice.op == Do.Choose) { return self.isKnown(choice.b, choice.block, load, paths, depth - 1) && self.isKnown(choice.c, choice.block, load, paths, depth - 1); }
        if (choice.op != Do.Phi || choice.block == self.header) { return false; }
        const list = self.graph.lists[choice.list].clone();
        const from = self.graph.blocks[choice.block].from.clone();
        for (const n of 0..list.length) { if (!self.isKnown(list[n], from[n], load, paths, depth - 1)) { return false; } }
        return true;
    }

    private function canStay(self: &Reader, pointer: u32, depth: u32): bool {
        if (pointer == self.pointer) { return true; }
        const value = self.graph.values[pointer];
        if (depth > 0 && value.op == Do.Choose) { return self.canStay(value.b, depth - 1) || self.canStay(value.c, depth - 1); }
        return depth > 0 && value.op == Do.Phi && value.block != self.header && self.graph.lists[value.list].iterate().some((item) => self.canStay(*item, depth - 1));
    }

    private function valueOf(self: &mut Reader, pointer: u32): u32 {
        if (self.known.get(&pointer) is Some(found)) { return *found; }
        const choice = self.graph.values[pointer];
        if (choice.op == Do.Choose) {
            const (yes, no) = (self.valueOf(choice.b), self.valueOf(choice.c));
            const own = self.graph.create(Value { ...choice, type: self.load.type, b: yes, c: no });
            // Whatever it chooses from was read by then.
            self.graph.blocks[choice.block].code.push(own);
            self.known.set(pointer, own);
            return own;
        }
        let items = Vector<u32>.new();
        for (const item of self.graph.lists[choice.list].clone().intoIterator()) { items.push(self.valueOf(item)); }
        const list = self.graph.addList(items);
        const own = self.graph.create(Value { ...NOTHING, op: Do.Phi, type: self.load.type, list: list, block: choice.block });
        self.graph.blocks[choice.block].code.insert(0, own);
        self.known.set(pointer, own);
        return own;
    }
}
