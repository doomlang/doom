// Ownership checks: use after move, conflicting borrows, and references that
// outlive their target.
//
// Every local that can hold references has two sets of loans. `outer` holds
// the loans of the reference itself, and `inner` those of all references
// stored behind or inside it. A loan is live while a local that holds it is
// used later. Functions need no lifetime annotations, because each one gets
// a summary of how loans flow from its parameters to its result.
import { Kind } from "./ast.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { Body, Instruction, Op, OperandKind, Projection } from "./mir.dm";
import { Severity } from "./source.dm";
import { EMPTY, SELF } from "./symbols.dm";
import { OWNED, SHAREABLE, TypeKind } from "./types.dm";

enum Part {
    Field,
    Payload,
    Index,
    // Through a shared reference, a mutable reference, or a raw pointer.
    Shared,
    Exclusive,
    Raw,
}

struct Element {
    kind: Part;
    index: u32;
}

// A place with implicit dereferences spelled out.
struct Path {
    root: u32;
    first: u32;
    count: u32;
    isGlobal: bool;
    // Goes through a raw pointer, which ends all tracking.
    isRaw: bool;
}

struct Loan {
    path: Path;
    exclusive: bool;
    node: u32;
}

// Loans held by a value.
struct Held {
    outer: Vector<u32>;
    inner: Vector<u32>;

    function empty(): Held {
        return Held { outer: Vector.new(), inner: Vector.new() };
    }

    function clone(self: &Held): Held {
        return Held { outer: self.outer.clone(), inner: self.inner.clone() };
    }

    function remove(self: &mut Held, loans: []u32): void {
        for (const list of [&mut self.outer, &mut self.inner]) {
            let i: usize = 0;
            while (i < list.length) {
                if (loans.contains(&list[i])) { list.removeAt(i); } else { i += 1; }
            }
        }
    }

    function all(self: &Held): Vector<u32> {
        let out = self.outer.clone();
        merge(&mut out, &self.inner);
        return out;
    }

    function isEmpty(self: &Held): bool {
        return self.outer.length == 0 && self.inner.length == 0;
    }
}

// Effect of a call on loans. Parameter i is symbol 2i for its own reference
// and 2i + 1 for the references behind it.
struct Summary {
    outer: Vector<u32>;
    inner: Vector<u32>;
    // Symbols stored behind each parameter.
    flows: Vector<Vector<u32>>;
    // Symbols stored where they live until the program ends.
    escapes: Vector<u32>;
}

struct Block {
    first: usize;
    // Position after the last instruction.
    end: usize;
    next: [u32; 2];
}

const NONE: u32 = 0xFFFFFFFF;
// Root of paths that start at a captured variable.
const CAPTURED: u32 = 0xFFFFFFFE;

struct Checker {
    compiler: &mut Compiler;
    summaries: Vector<Summary>;
    // State of the function being checked
    report: bool;
    blocks: Vector<Block>;
    elements: Vector<Element>;
    paths: Vector<Path>;
    loans: Vector<Loan>;
    loanIds: Map<u64, u32>;
    parameters: u32;
    // Loans held by each local.
    held: Vector<Held>;
    active: Vector<u32>;
    escaped: Vector<u32>;
    result: Summary;
    tracked: Vector<bool>;
    // Moves that were already part of an error.
    reported: Vector<u32>;
}

// Add the items of a sorted set to another. Returns whether it grew.
function merge(into: &mut Vector<u32>, items: []u32): bool {
    let changed = false;
    for (const item of items) {
        let at: usize = into.length;
        while (at > 0 && into[at - 1] > *item) { at -= 1; }
        if (at > 0 && into[at - 1] == *item) { continue; }
        into.insert(at, *item);
        changed = true;
    }
    return changed;
}

function emptySummary(parameters: usize): Summary {
    let flows = Vector<Vector<u32>>.new();
    for (const _ of 0..parameters) { flows.push(Vector.new()); }
    return Summary { outer: Vector.new(), inner: Vector.new(), flows: flows, escapes: Vector.new() };
}

extend Checker {
    // Split a body into blocks.
    private function split(self: &mut Checker, body: &Body): void {
        self.blocks.clear();
        let labels = Vector<u32>.new();
        labels.resize(body.labels.length, NONE);
        let first: usize = 0;
        for (const i of 0..body.code.length) {
            const op = body.code[i].op;
            if (op == Op.Label && i > first) {
                self.blocks.push(Block { first: first, end: i, next: [NONE, NONE] });
                first = i;
            }
            if (op == Op.Label) { labels[body.code[i].a as usize] = self.blocks.length as u32; }
            if (op == Op.Jump || op == Op.Branch || op == Op.Return || op == Op.Unreachable) {
                self.blocks.push(Block { first: first, end: i + 1, next: [NONE, NONE] });
                first = i + 1;
            }
        }
        if (first < body.code.length) { self.blocks.push(Block { first: first, end: body.code.length, next: [NONE, NONE] }); }
        for (const b of 0..self.blocks.length) {
            const last = body.code[self.blocks[b].end - 1];
            const following = b + 1 < self.blocks.length ? b as u32 + 1 : NONE;
            self.blocks[b].next = match (last.op) {
                Jump => [labels[last.a as usize], NONE],
                Branch => [following, labels[last.b as usize]],
                Return | Unreachable => [NONE, NONE],
                _ => [following, NONE],
            };
        }
    }

    private function buildPaths(self: &mut Checker, body: &Body): void {
        self.elements.clear();
        self.paths.clear();
        for (const id of 0..body.places.length) {
            const place = body.places[id];
            const first = self.elements.length as u32;
            let root = place.local;
            let isRaw = false;
            let type = place.isGlobal || place.local as usize >= body.locals.length
                ? place.type : body.locals[place.local as usize].type;
            for (const i of 0..place.count) {
                const step = body.step(place, i);
                const kind = self.compiler.types.kind(type);
                const isView = kind == TypeKind.Slice || kind == TypeKind.Str;
                if (step.kind == Projection.Capture) {
                    root = CAPTURED;
                    self.elements.push(Element { kind: Part.Field, index: step.index });
                } else if (step.kind == Projection.Dereference || step.kind == Projection.Index && (isView || kind == TypeKind.Pointer)) {
                    const isPointer = kind == TypeKind.Pointer;
                    if (isPointer) { isRaw = true; }
                    const exclusive = self.compiler.types.isMutable(type);
                    self.elements.push(Element { kind: isPointer ? Part.Raw : exclusive ? Part.Exclusive : Part.Shared, index: 0 });
                    if (step.kind == Projection.Index) { self.elements.push(Element { kind: Part.Index, index: 0 }); }
                } else {
                    const part = match (step.kind) { Field => Part.Field, Payload => Part.Payload, _ => Part.Index };
                    const index = part == Part.Index ? 0 : step.index + step.variant * 65536;
                    self.elements.push(Element { kind: part, index: index });
                }
                type = step.type;
            }
            const count = self.elements.length as u32 - first;
            self.paths.push(Path { root: root, first: first, count: count, isGlobal: place.isGlobal, isRaw: isRaw });
        }
    }

    private function element(self: &Checker, path: Path, index: u32): Element {
        return self.elements[(path.first + index) as usize];
    }

    // Whether one path is a prefix of the other.
    private function overlaps(self: &Checker, left: Path, right: Path): bool {
        if (left.root != right.root || left.isGlobal != right.isGlobal) { return false; }
        for (const i of 0..left.count.min(right.count)) {
            const a = self.element(left, i);
            const b = self.element(right, i);
            if (a.kind != b.kind || a.index != b.index) { return false; }
        }
        return true;
    }

    // Moves

    // Report values that are used after they were moved. The state of a block
    // is the set of moves that may have happened before it.
    private function checkMoves(self: &mut Checker, body: &Body): void {
        let moves = Vector<u32>.new();
        for (const operand of &body.operands) {
            if (operand.kind == OperandKind.Move && !self.paths[operand.value as usize].isRaw) { moves.push(operand.value as u32); }
        }
        const unset = body.code.iterate().some((i) => i.op == Op.Empty);
        if (moves.length == 0 && !unset) { return; }
        self.reported.clear();
        let entry = Vector<Vector<u32>>.new();
        let queued = Vector<bool>.new();
        for (const _ of 0..self.blocks.length) {
            entry.push(Vector.new());
            queued.push(true);
        }
        // Instructions that moved each place, for diagnostics.
        let origins = Map<u32, u32>.new();
        let changed = true;
        while (changed) {
            changed = false;
            for (const b of 0..self.blocks.length) {
                if (!queued[b]) { continue; }
                queued[b] = false;
                let state = entry[b].clone();
                const block = self.blocks[b];
                for (const i of block.first..block.end) { self.moveStep(body, body.code[i], &mut state, &mut origins, false); }
                for (const next of block.next) {
                    if (*next == NONE) { continue; }
                    if (merge(&mut entry[*next as usize], &state)) {
                        queued[*next as usize] = true;
                        changed = true;
                    }
                }
            }
        }
        for (const b of 0..self.blocks.length) {
            let state = entry[b].clone();
            const block = self.blocks[b];
            for (const i of block.first..block.end) { self.moveStep(body, body.code[i], &mut state, &mut origins, true); }
        }
    }

    // Apply one instruction to the set of moved places.
    private function moveStep(
        self: &mut Checker, body: &Body, i: Instruction, state: &mut Vector<u32>, origins: &mut Map<u32, u32>, report: bool,
    ): void {
        if (i.op == Op.Empty) {
            merge(state, [i.dest]);
            origins.set(i.dest, i.node);
            return;
        }
        let operands = Vector<u32>.new();
        listOperands(body, i, &mut operands);
        for (const id of &operands) {
            const operand = body.operand(*id);
            if (operand.kind != OperandKind.Copy && operand.kind != OperandKind.Move) { continue; }
            const place = operand.value as u32;
            if (report) { self.checkUse(body, place, i.node, state, origins); }
            if (operand.kind == OperandKind.Move && !self.paths[place as usize].isRaw) {
                merge(state, [place]);
                origins.set(place, i.node);
            }
        }
        if (i.op == Op.Borrow || i.op == Op.Tag) {
            if (report) { self.checkUse(body, i.a, i.node, state, origins); }
        }
        if (i.dest != 0 && i.op != Op.Drop && i.op != Op.DropValue && i.op != Op.Live && i.op != Op.Empty) {
            const path = self.paths[i.dest as usize];
            // Storing into a part needs the rest to be present.
            let n: usize = 0;
            while (n < state.length) {
                const other = self.paths[state[n] as usize];
                if (self.overlaps(path, other)) {
                    if (other.count >= path.count) {
                        state.removeAt(n);
                        continue;
                    }
                    if (report) { self.reportMoved(body, state[n], i.node, origins); }
                }
                n += 1;
            }
        }
    }

    private function checkUse(
        self: &mut Checker, body: &Body, place: u32, node: u32, state: &Vector<u32>, origins: &Map<u32, u32>,
    ): void {
        for (const moved of state) {
            if (self.overlaps(self.paths[place as usize], self.paths[*moved as usize])) {
                self.reportMoved(body, *moved, node, origins);
                return;
            }
        }
    }

    private function reportMoved(self: &mut Checker, body: &Body, moved: u32, node: u32, origins: &Map<u32, u32>): void {
        // Report one use for each move.
        const origin = origins.get(moved);
        if (origin != null) {
            if (self.reported.contains(origin!)) { return; }
            self.reported.push(*origin!);
        }
        const name = self.describe(body, self.paths[moved as usize]);
        const source = self.compiler.ast.get(origin == null ? 0 : *origin!);
        if (source.kind == Kind.Let && source.c == 0) {
            self.compiler.errorAt(node, `${name} may not have a value yet`);
            return;
        }
        const before = self.compiler.sources.errors;
        self.compiler.errorAt(node, `${name} was moved and can no longer be used`);
        if (self.compiler.sources.errors == before) { return; }
        if (origin != null) { self.note(*origin!, *origin! == node ? "it was moved here in an earlier loop iteration" : "it was moved here"); }
    }

    private function note(self: &mut Checker, node: u32, message: str): void {
        const at = self.compiler.ast.get(node);
        self.compiler.sources.report(Severity.Note, at.start, at.end, String.from(message));
    }

    // Name a path for diagnostics.
    private function describe(self: &Checker, body: &Body, path: Path): String {
        if (path.root == CAPTURED) { return String.from("a captured value"); }
        if (path.isGlobal) { return String.from("a global"); }
        const local = body.locals[path.root as usize];
        if (local.name == EMPTY) { return String.from("a temporary value"); }
        let text = `'${self.compiler.text(local.name)}`;
        let type = local.type;
        for (const i of 0..path.count) {
            const part = self.element(path, i);
            const ty = self.compiler.types.get(type);
            if (part.kind == Part.Shared || part.kind == Part.Exclusive) {
                if (ty.kind != TypeKind.Reference) { break; }
                type = self.compiler.types.argument(type, 0);
                continue;
            }
            if (part.kind != Part.Field || ty.kind != TypeKind.Struct) { break; }
            const fields = self.compiler.ast.get(ty.data).c;
            text.push(`.${self.compiler.text(self.compiler.ast.get(self.compiler.ast.item(fields, part.index)).a)}`);
            // Deeper names would need the type of the field.
            break;
        }
        text.push("'");
        return text;
    }

    // Loans

    private function symbols(self: &Checker): u32 {
        return self.parameters * 2;
    }

    // A reference made from a raw pointer, and a value read through one.
    private function unknownReference(self: &Checker): u32 {
        return self.symbols();
    }

    private function unknownValue(self: &Checker): u32 {
        return self.symbols() + 1;
    }

    private function firstLoan(self: &Checker): u32 {
        return self.symbols() + 2;
    }

    private function loan(self: &mut Checker, key: u64, path: Path, exclusive: bool, node: u32): u32 {
        const known = self.loanIds.get(key);
        if (known != null) { return *known!; }
        self.loans.push(Loan { path: path, exclusive: exclusive, node: node });
        const id = self.firstLoan() + self.loans.length as u32 - 1;
        self.loanIds.set(key, id);
        return id;
    }

    // Whether a value is itself a reference.
    private function isReference(self: &Checker, type: u32): bool {
        return match (self.compiler.types.kind(type)) {
            Reference | Slice | Str | Function => true,
            _ => false,
        };
    }

    // Keep only the loans a type can hold.
    private function fit(self: &mut Checker, type: u32, held: Held): Held {
        if (!self.compiler.holdsBorrow(type)) { return Held.empty(); }
        if (!self.isReference(type)) { return Held { outer: Vector.new(), inner: held.all() }; }
        const kind = self.compiler.types.kind(type);
        const deep = kind == TypeKind.Function
            || kind != TypeKind.Str && self.compiler.holdsBorrow(self.compiler.types.argument(type, 0));
        return deep ? held : Held { outer: held.outer, inner: Vector.new() };
    }

    // Loans held by the value in a place.
    private function valueAt(self: &mut Checker, path: Path, type: u32): Held {
        if (path.isGlobal) { return Held.empty(); }
        if (path.isRaw) {
            const unknown = self.unknownValue();
            return self.fit(type, Held { outer: Vector.from([unknown]), inner: Vector.from([unknown]) });
        }
        if (path.root == CAPTURED) { return Held.empty(); }
        const root = &self.held[path.root as usize];
        const held = path.count == 0
            ? Held { outer: root.outer.clone(), inner: root.inner.clone() }
        : Held { outer: root.inner.clone(), inner: root.inner.clone() };
        return self.fit(type, held);
    }

    // Read an operand and return its loans. Copying a mutable reference
    // borrows its target again.
    private function read(self: &mut Checker, body: &Body, id: u32, node: u32): Held {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Copy && operand.kind != OperandKind.Move) { return Held.empty(); }
        const path = self.paths[operand.value as usize];
        const isMove = operand.kind == OperandKind.Move;
        self.access(body, path, isMove, false, node);
        let held = self.valueAt(path, operand.type);
        if (isMove && path.count == 0 && !path.isGlobal) { self.assignLocal(path.root, Held.empty()); }
        const kind = self.compiler.types.kind(operand.type);
        const isView = kind == TypeKind.Reference || kind == TypeKind.Slice;
        const isTemporary = !path.isGlobal && path.count == 0 && body.locals[path.root as usize].temporary;
        if (isView && self.compiler.types.isMutable(operand.type) && !isTemporary && !path.isGlobal && !path.isRaw) {
            const target = self.extended(path);
            self.access(body, target, true, false, node);
            const loan = self.loan(id as u64 << 32, target, true, node);
            merge(&mut held.outer, [loan]);
        }
        return held;
    }

    // The path behind a mutable reference.
    private function extended(self: &mut Checker, path: Path): Path {
        const first = self.elements.length as u32;
        for (const i of 0..path.count) {
            const element = self.element(path, i);
            self.elements.push(element);
        }
        self.elements.push(Element { kind: Part.Exclusive, index: 0 });
        return Path { root: path.root, first: first, count: path.count + 1, isGlobal: path.isGlobal, isRaw: path.isRaw };
    }

    private function assignLocal(self: &mut Checker, local: u32, held: Held): void {
        const isEmpty = held.isEmpty();
        const wasEmpty = self.held[local as usize].isEmpty();
        self.held[local as usize] = held;
        if (!isEmpty && wasEmpty) { self.active.push(local); }
        if (isEmpty && !wasEmpty) { self.deactivate(local); }
    }

    private function deactivate(self: &mut Checker, local: u32): void {
        for (const i of 0..self.active.length) {
            if (self.active[i] == local) {
                self.active.swapRemove(i);
                return;
            }
        }
    }

    // Add loans to the values stored in a local.
    private function addInner(self: &mut Checker, local: u32, body: &Body, loans: []u32): void {
        if (loans.length == 0 || !self.compiler.holdsBorrow(body.locals[local as usize].type)) { return; }
        const wasEmpty = self.held[local as usize].isEmpty();
        merge(&mut self.held[local as usize].inner, loans);
        if (wasEmpty) { self.active.push(local); }
    }

    // Record that loans are stored behind other loans.
    private function storeBehind(self: &mut Checker, body: &Body, targets: []u32, loans: []u32): void {
        if (loans.length == 0) { return; }
        const first = self.firstLoan();
        for (const target of targets) {
            if (*target < self.symbols()) {
                self.outlive(loans);
                let symbols = Vector<u32>.new();
                for (const loan of loans) { if (*loan < self.symbols()) { symbols.push(*loan); } }
                merge(&mut self.result.flows[(*target / 2) as usize], &symbols);
            } else if (*target >= first) {
                const loan = self.loans[(*target - first) as usize];
                if (loan.exclusive && !loan.path.isGlobal && loan.path.root < CAPTURED) { self.addInner(loan.path.root, body, loans); }
            }
        }
    }

    // Loans of local places that are stored outside the function must hold
    // until it returns.
    private function outlive(self: &mut Checker, loans: []u32): void {
        const first = self.firstLoan();
        for (const loan of loans) { if (*loan >= first) { merge(&mut self.escaped, [*loan]); } }
    }

    // Also demand it from the values that callers pass.
    private function outliveAll(self: &mut Checker, loans: []u32): void {
        self.outlive(loans);
        let symbols = Vector<u32>.new();
        for (const loan of loans) { if (*loan < self.symbols()) { symbols.push(*loan); } }
        merge(&mut self.result.escapes, &symbols);
    }

    // Store a value in a place.
    private function store(self: &mut Checker, body: &Body, place: u32, held: Held, node: u32): void {
        const path = self.paths[place as usize];
        self.access(body, path, true, true, node);
        const type = body.place(place).type;
        const kept = self.fit(type, held);
        if (path.isGlobal || path.root == CAPTURED) {
            const loans = kept.all();
            self.outlive(&loans);
            let symbols = Vector<u32>.new();
            for (const loan of &loans) { if (*loan < self.symbols()) { symbols.push(*loan); } }
            merge(&mut self.result.escapes, &symbols);
            if (symbols.length > 0 && self.report && path.root == CAPTURED) {
                self.compiler.errorAt(node, "a closure cannot keep a reference that it receives as an argument");
            }
            return;
        }
        if (path.count == 0) {
            const old = self.loansThrough(path.root);
            if (old.length == 0) {
                self.assignLocal(path.root, kept);
                return;
            }
            for (const local of self.active.clone().intoIterator()) {
                self.held[local as usize].remove(&old);
                if (self.held[local as usize].isEmpty()) { self.deactivate(local); }
            }
            let fresh = kept;
            fresh.remove(&old);
            self.assignLocal(path.root, fresh);
            return;
        }
        const loans = kept.all();
        if (path.isRaw) {
            self.storeUnknown(&loans);
            return;
        }
        self.addInner(path.root, body, &loans);
        let index = path.count;
        while (index > 0) {
            index -= 1;
            if (self.element(path, index).kind != Part.Exclusive) { continue; }
            const root = &self.held[path.root as usize];
            const targets = index == 0 ? root.outer.clone() : root.inner.clone();
            self.storeBehind(body, &targets, &loans);
            return;
        }
    }

    // Loans of places behind a reference in a local. They refer to the old
    // target, so they end when the local gets a new value.
    private function loansThrough(self: &Checker, local: u32): Vector<u32> {
        let out = Vector<u32>.new();
        for (const n of 0..self.loans.length) {
            const path = self.loans[n].path;
            if (path.root != local || path.isGlobal || path.isRaw) { continue; }
            for (const i of 0..path.count) {
                const kind = self.element(path, i).kind;
                if (kind != Part.Shared && kind != Part.Exclusive) { continue; }
                out.push(self.firstLoan() + n as u32);
                break;
            }
        }
        return out;
    }

    // Unsafe code stored a value through a pointer. Assume that it belongs to
    // `self`, or to every mutable parameter of a plain function.
    private function storeUnknown(self: &mut Checker, loans: []u32): void {
        let symbols = Vector<u32>.new();
        for (const loan of loans) { if (*loan < self.symbols()) { symbols.push(*loan); } }
        if (symbols.length == 0) { return; }
        merge(&mut self.result.flows[0], &symbols);
    }

    // Accesses

    // Check a read or write against live loans. A shallow write replaces a
    // place without touching what references in it point to.
    private function access(self: &mut Checker, body: &Body, path: Path, write: bool, shallow: bool, node: u32): void {
        if (path.isGlobal || path.root == CAPTURED) { return; }
        const first = self.firstLoan();
        for (const n of 0..self.active.length + 1) {
            const isEscape = n == self.active.length;
            const local = isEscape ? 0 : self.active[n];
            for (const side of 0..2) {
                const count = isEscape ? (side == 0 ? self.escaped.length : 0)
                    : side == 0 ? self.held[local as usize].outer.length : self.held[local as usize].inner.length;
                for (const i of 0..count) {
                    const id = isEscape ? self.escaped[i]
                        : side == 0 ? self.held[local as usize].outer[i] : self.held[local as usize].inner[i];
                    if (id < first) { continue; }
                    const loan = self.loans[(id - first) as usize];
                    if (!write && !loan.exclusive) { continue; }
                    if (self.conflicts(path, loan, shallow)) {
                        self.reportConflict(body, path, loan, write, node);
                        return;
                    }
                }
            }
        }
    }

    private function conflicts(self: &Checker, path: Path, loan: Loan, shallow: bool): bool {
        const other = loan.path;
        if (path.root != other.root || other.isGlobal || !self.overlaps(path, other)) { return false; }
        // Raw pointers end tracking, so only the pointer itself is read.
        for (const i of path.count..other.count.max(path.count)) {
            const kind = self.element(other, i).kind;
            if (kind == Part.Shared || shallow && kind == Part.Exclusive) { return false; }
        }
        return true;
    }

    private function reportConflict(self: &mut Checker, body: &Body, path: Path, loan: Loan, write: bool, node: u32): void {
        if (!self.report) { return; }
        const name = self.describe(body, path);
        const before = self.compiler.sources.errors;
        const action = write ? "changed, moved, or mutably borrowed" : "used";
        const kind = loan.exclusive ? "mutably borrowed" : "borrowed";
        self.compiler.errorAt(node, `${name} cannot be ${action} while it is ${kind}`);
        if (self.compiler.sources.errors > before && loan.node != node) { self.note(loan.node, "it is borrowed here"); }
    }

    private function tooShort(self: &mut Checker, body: &Body, path: Path, node: u32): void {
        const name = self.describe(body, path);
        const before = self.compiler.sources.errors;
        self.compiler.errorAt(node, `${name} does not live long enough for this borrow`);
        const type = body.locals[path.root as usize].type;
        if (self.compiler.sources.errors > before && path.count == 0 && self.compiler.types.isOwnedFunction(type)) {
            self.note(node, "the type of a function that owns its captures is written `move (A) => B`");
        }
    }

    // A local goes out of scope.
    private function endLocal(self: &mut Checker, body: &Body, local: u32, node: u32): void {
        const path = Path { root: local, first: 0, count: 0, isGlobal: false, isRaw: false };
        self.assignLocal(local, Held.empty());
        if (!self.report) { return; }
        const first = self.firstLoan();
        const total = self.active.length;
        for (const n of 0..total + 1) {
            const loans = n == total ? self.escaped.clone() : self.held[self.active[n] as usize].all();
            for (const id of &loans) {
                if (*id < first) { continue; }
                const loan = self.loans[(*id - first) as usize];
                if (!self.conflicts(path, loan, true)) { continue; }
                self.tooShort(body, path, loan.node);
                return;
            }
        }
    }

    // Instructions

    private function step(self: &mut Checker, body: &Body, i: Instruction, dying: []u32): void {
        match (i.op) {
            Label | Jump | Trap | Unreachable | Live | Empty => { return; },
            Borrow => {
                const path = self.paths[i.a as usize];
                self.access(body, path, i.kind == 1, false, i.node);
                const held = self.borrowed(body, i.a, path, i.kind == 1, i.node);
                self.kill(dying, i.dest);
                self.store(body, i.dest, held, i.node);
                self.kill(dying, 0);
                return;
            },
            Tag => { self.access(body, self.paths[i.a as usize], false, true, i.node); },
            Drop => {
                const path = self.paths[i.dest as usize];
                self.kill(dying, 0);
                if (self.report) { self.dropLocal(body, path, i.node); }
                return;
            },
            DropValue => {
                self.access(body, self.paths[i.dest as usize], true, true, i.node);
                self.kill(dying, 0);
                return;
            },
            End => {
                self.endLocal(body, i.a, i.node);
                return;
            },
            Return => {
                const held = self.valueAt(Path { root: 0, first: 0, count: 0, isGlobal: false, isRaw: false }, body.result);
                const outer = self.exported(body, &held.outer);
                const inner = self.exported(body, &held.inner);
                merge(&mut self.result.outer, &outer);
                merge(&mut self.result.inner, &inner);
                return;
            },
            _ => {},
        }
        let operands = Vector<u32>.new();
        listOperands(body, i, &mut operands);
        let values = Vector<Held>.new();
        for (const id of &operands) { values.push(self.read(body, *id, i.node)); }
        let held = Held.empty();
        match (i.op) {
            Call => { held = self.applySummary(body, i.a, &values); },
            CallValue | CallMethod => {
                // Nothing is known about the callee, so its result can hold
                // everything it receives, and mutable arguments can store
                // the others. Closures never keep their arguments.
                let all = Vector<u32>.new();
                for (const value of &values) { merge(&mut all, &value.all()); }
                for (const n of 0..operands.length) {
                    const type = body.operand(operands[n]).type;
                    if (self.compiler.types.kind(type) != TypeKind.Reference || !self.compiler.types.isMutable(type)) { continue; }
                    if (!self.compiler.holdsBorrow(self.compiler.types.argument(type, 0))) { continue; }
                    let given = Vector<u32>.new();
                    for (const m of 0..values.length) { if (m != n) { merge(&mut given, &values[m].all()); } }
                    const targets = self.targetsOf(&values[n], type);
                    self.storeBehind(body, &targets, &given);
                }
                held = Held { outer: all.clone(), inner: all };
            },
            Intrinsic => {
                if (self.compiler.text(i.a) == "requireStatic") { self.outliveAll(&values[0].inner); }
                const reference = self.unknownReference();
                const value = self.unknownValue();
                if (i.dest != 0) { held = Held { outer: Vector.from([reference]), inner: Vector.from([value]) }; }
            },
            Aggregate => {
                // A slice made from a reference refers to the same place.
                const isView = i.dest != 0 && self.compiler.types.kind(body.place(i.dest).type) == TypeKind.Slice;
                if (isView) { held = values[0].clone(); }
                for (const value of &values) {
                    if (isView) { break; }
                    merge(&mut held.outer, &value.all());
                    merge(&mut held.inner, &value.all());
                }
            },
            _ => {
                for (const value of &values) {
                    merge(&mut held.outer, &value.outer);
                    merge(&mut held.inner, &value.inner);
                }
            },
        }
        if (i.op == Op.MakeClosure && self.compiler.types.get(body.place(i.dest).type).data == (OWNED | SHAREABLE)) {
            // Another thread can run the function after this one returns.
            self.outliveAll(&held.all());
        }
        self.kill(dying, i.dest);
        if (i.dest != 0) { self.store(body, i.dest, held, i.node); }
        self.kill(dying, 0);
    }

    // Forget the loans of locals that are not used again. Locals that a
    // destination goes through stay until the instruction is complete.
    private function kill(self: &mut Checker, dying: []u32, dest: u32): void {
        const kept = dest == 0 ? NONE : self.paths[dest as usize].root;
        for (const local of dying) { if (*local != kept) { self.assignLocal(*local, Held.empty()); } }
    }

    // Loans of a new reference to a place.
    private function borrowed(self: &mut Checker, body: &Body, place: u32, path: Path, exclusive: bool, node: u32): Held {
        const type = body.place(place).type;
        const inner = self.valueAt(path, type).all();
        if (path.isGlobal) { return Held { outer: Vector.new(), inner: inner }; }
        if (path.isRaw) { return Held { outer: Vector.from([self.unknownReference()]), inner: inner }; }
        let outer = Vector<u32>.new();
        let index = path.count;
        let shared = false;
        while (index > 0) {
            index -= 1;
            const kind = self.element(path, index).kind;
            if (kind != Part.Shared && kind != Part.Exclusive) { continue; }
            if (path.root != CAPTURED) {
                const root = &self.held[path.root as usize];
                merge(&mut outer, index == 0 ? &root.outer : &root.inner);
            }
            if (kind == Part.Shared) {
                shared = true;
                break;
            }
        }
        // Data behind a shared reference cannot change, so it needs no loan.
        if (!shared && path.root != CAPTURED) {
            const loan = self.loan(place as u64 | (exclusive ? 1 as u64 << 63 : 0), path, exclusive, node);
            merge(&mut outer, [loan]);
        }
        return Held { outer: outer, inner: inner };
    }

    private function dropLocal(self: &mut Checker, body: &Body, path: Path, node: u32): void {
        const first = self.firstLoan();
        for (const n of 0..self.active.length) {
            const local = self.active[n];
            if (local == path.root) { continue; }
            for (const id of &self.held[local as usize].all()) {
                if (*id < first) { continue; }
                const loan = self.loans[(*id - first) as usize];
                if (!self.conflicts(path, loan, true)) { continue; }
                self.tooShort(body, path, loan.node);
                return;
            }
        }
    }

    // Express loans by the parameters they came from.
    private function exported(self: &Checker, body: &Body, loans: []u32): Vector<u32> {
        let out = Vector<u32>.new();
        for (const loan of loans) {
            if (*loan < self.symbols()) { merge(&mut out, [*loan]); }
            const isReference = *loan == self.unknownReference();
            if (!isReference && *loan != self.unknownValue()) { continue; }
            // Unsafe code made this value. It belongs to `self`, or to every
            // parameter of a plain function.
            const isMethod = self.parameters > 0 && body.locals[1].name == SELF;
            for (const i of 0..(isMethod ? 1 as u32 : self.parameters)) {
                const direct = self.isReference(body.locals[i as usize + 1].type);
                if (isReference && direct) { merge(&mut out, [i * 2]); } else { merge(&mut out, [i * 2 + 1]); }
            }
        }
        return out;
    }

    // Loans of the places that a reference argument lets a callee change.
    private function targetsOf(self: &mut Checker, held: &Held, type: u32): Vector<u32> {
        const isReference = self.isReference(type);
        const inner = isReference && self.compiler.types.kind(type) != TypeKind.Str && self.compiler.types.kind(type) != TypeKind.Function
            ? self.compiler.types.argument(type, 0) : type;
        return isReference && !self.canChange(inner, &mut Vector.new()) ? held.outer.clone() : held.all();
    }

    // Whether a type contains mutable references.
    private function canChange(self: &mut Checker, type: u32, seen: &mut Vector<u32>): bool {
        if (seen.asSlice().contains(&type)) { return false; }
        seen.push(type);
        const kind = self.compiler.types.kind(type);
        if (kind == TypeKind.Reference || kind == TypeKind.Slice) {
            return self.compiler.types.isMutable(type) || self.canChange(self.compiler.types.argument(type, 0), seen);
        }
        if (kind == TypeKind.Dyn || kind == TypeKind.Function) { return true; }
        for (const item of self.compiler.types.argumentList(type).intoIterator()) { if (self.canChange(item, seen)) { return true; } }
        for (const part of self.compiler.parts(type).intoIterator()) { if (self.canChange(part, seen)) { return true; } }
        return false;
    }

    private function applySummary(self: &mut Checker, body: &Body, id: u32, values: &Vector<Held>): Held {
        const kind = self.compiler.instances[id as usize].kind;
        if (kind == InstanceKind.Foreign) {
            let all = Vector<u32>.new();
            for (const value of values) { merge(&mut all, &value.all()); }
            return Held { outer: all.clone(), inner: all };
        }
        const outer = translated(&self.summaries[id as usize].outer, values);
        const inner = translated(&self.summaries[id as usize].inner, values);
        for (const i of 0..values.length) {
            const flow = translated(&self.summaries[id as usize].flows[i], values);
            if (flow.length == 0) { continue; }
            const targets = self.targetsOf(&values[i], self.compiler.instances[id as usize].parameters[i]);
            self.storeBehind(body, &targets, &flow);
        }
        const escapes = translated(&self.summaries[id as usize].escapes, values);
        if (escapes.length > 0) {
            self.outlive(&escapes);
            let symbols = Vector<u32>.new();
            for (const loan of &escapes) { if (*loan < self.symbols()) { symbols.push(*loan); } }
            merge(&mut self.result.escapes, &symbols);
        }
        return Held { outer: outer, inner: inner };
    }

    // Liveness

    // Whether destroying a value runs code that can use its references.
    private function dropUses(self: &mut Checker, type: u32): bool {
        if (!self.compiler.needsDrop(type) || !self.compiler.holdsBorrow(type)) { return false; }
        if (self.compiler.types.isOwnedFunction(type)) { return true; }
        const method = self.compiler.dropMethod(type);
        if (method != null) {
            const module = method!.module;
            // Collections only destroy their elements.
            const isLibrary = self.compiler.modules[module as usize].path.startsWith(self.compiler.standard.asStr());
            if (!isLibrary) { return true; }
            for (const item of self.compiler.types.argumentList(type).intoIterator()) { if (self.dropUses(item)) { return true; } }
            return false;
        }
        for (const part of self.compiler.parts(type).intoIterator()) { if (self.dropUses(part)) { return true; } }
        return false;
    }

    // Collect the locals an instruction uses and the one it replaces.
    private function usesOf(self: &mut Checker, body: &Body, i: Instruction, uses: &mut Vector<u32>): u32 {
        let defined = NONE;
        let operands = Vector<u32>.new();
        listOperands(body, i, &mut operands);
        for (const id of &operands) {
            const operand = body.operand(*id);
            if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) { self.addUse(self.paths[operand.value as usize], uses); }
        }
        match (i.op) {
            Borrow | Tag => { self.addUse(self.paths[i.a as usize], uses); },
            Return => { uses.push(0); },
            End => { defined = i.a; },
            Drop => {
                const path = self.paths[i.dest as usize];
                if (self.dropUses(body.place(i.dest).type)) { self.addUse(path, uses); }
                return NONE;
            },
            _ => {},
        }
        if (i.dest != 0) {
            const path = self.paths[i.dest as usize];
            if (path.count == 0 && !path.isGlobal && i.op != Op.Live && i.op != Op.Empty) {
                defined = path.root;
            } else if (i.op != Op.Live && i.op != Op.Empty) {
                self.addUse(path, uses);
            }
        }
        return defined;
    }

    private function addUse(self: &Checker, path: Path, uses: &mut Vector<u32>): void {
        if (!path.isGlobal && path.root != CAPTURED && self.tracked[path.root as usize]) { uses.push(path.root); }
    }

    // Compute the live tracked locals at the start of every block.
    private function liveness(self: &mut Checker, body: &Body): Vector<Vector<u32>> {
        let entry = Vector<Vector<u32>>.new();
        for (const _ of 0..self.blocks.length) { entry.push(Vector.new()); }
        let changed = true;
        while (changed) {
            changed = false;
            let b = self.blocks.length;
            while (b > 0) {
                b -= 1;
                let live = self.liveAtEnd(b, &entry);
                const block = self.blocks[b];
                let i = block.end;
                while (i > block.first) {
                    i -= 1;
                    self.liveStep(body, body.code[i], &mut live);
                }
                if (merge(&mut entry[b], &live)) { changed = true; }
            }
        }
        return entry;
    }

    private function liveAtEnd(self: &Checker, block: usize, entry: &Vector<Vector<u32>>): Vector<u32> {
        let live = Vector<u32>.new();
        for (const next of self.blocks[block].next) {
            if (*next != NONE) { merge(&mut live, &entry[*next as usize]); }
        }
        return live;
    }

    private function liveStep(self: &mut Checker, body: &Body, i: Instruction, live: &mut Vector<u32>): void {
        let uses = Vector<u32>.new();
        const defined = self.usesOf(body, i, &mut uses);
        if (defined != NONE) {
            const at = live.asSlice().indexOf(&defined);
            if (at != null) { live.removeAt(at!); }
        }
        merge(live, &uses);
    }

    // Functions

    // Check one function. Returns whether its summary changed.
    private function check(self: &mut Checker, id: usize, body: &Body, report: bool): bool {
        self.report = report;
        self.split(body);
        self.buildPaths(body);
        if (report) { self.checkMoves(body); }
        self.parameters = body.parameters;
        self.loans.clear();
        self.loanIds.clear();
        self.escaped.clear();
        self.result = emptySummary(body.parameters as usize);
        self.tracked.clear();
        let any = false;
        for (const local of &body.locals) {
            const holds = self.compiler.holdsBorrow(local.type);
            if (holds) { any = true; }
            self.tracked.push(holds);
        }
        if (!any || self.blocks.length == 0) { return false; }
        const live = self.liveness(body);
        // Loans held at the start of every block.
        let entry = Vector<Vector<(u32, Held)>>.new();
        let queued = Vector<bool>.new();
        for (const b of 0..self.blocks.length) {
            entry.push(Vector.new());
            queued.push(b == 0);
        }
        for (const i of 0..body.parameters) {
            const type = body.locals[i as usize + 1].type;
            const held = self.fit(type, Held { outer: Vector.from([i * 2]), inner: Vector.from([i * 2 + 1]) });
            if (!held.isEmpty()) { entry[0].push((i + 1, held)); }
        }
        self.report = false;
        let changed = true;
        while (changed) {
            changed = false;
            for (const b of 0..self.blocks.length) {
                if (!queued[b]) { continue; }
                queued[b] = false;
                self.runBlock(body, b, &entry, &live);
                for (const next of self.blocks[b].next) {
                    if (*next == NONE) { continue; }
                    const target = *next as usize;
                    // Forward edges always need one visit.
                    if (self.join(&mut entry[target], &live[target]) || target > b) {
                        queued[target] = true;
                        changed = true;
                    }
                }
            }
        }
        if (report) {
            self.report = true;
            for (const b of 0..self.blocks.length) { self.runBlock(body, b, &entry, &live); }
        }
        return self.publish(id);
    }

    private function runBlock(self: &mut Checker, body: &Body, b: usize, entry: &Vector<Vector<(u32, Held)>>, live: &Vector<Vector<u32>>): void {
        self.held.clear();
        self.active.clear();
        for (const _ of 0..body.locals.length) { self.held.push(Held.empty()); }
        for (const item of &entry[b]) {
            self.assignLocal(item.0, Held { outer: item.1.outer.clone(), inner: item.1.inner.clone() });
        }
        const block = self.blocks[b];
        // Find the last use of every local in this block.
        let dying = Vector<(usize, u32)>.new();
        let state = self.liveAtEnd(b, live);
        let i = block.end;
        while (i > block.first) {
            i -= 1;
            let uses = Vector<u32>.new();
            const defined = self.usesOf(body, body.code[i], &mut uses);
            if (defined != NONE) {
                const at = state.asSlice().indexOf(&defined);
                if (at != null) { state.removeAt(at!); }
            }
            for (const local of &uses) {
                if (merge(&mut state, [*local])) { dying.push((i, *local)); }
            }
        }
        let ending = Vector<u32>.new();
        for (const at of block.first..block.end) {
            ending.clear();
            while (dying.length > 0 && dying[dying.length - 1].0 == at) { ending.push(dying.pop()!.1); }
            self.step(body, body.code[at], &ending);
        }
    }

    // Add the current loans to the entry state of a block.
    private function join(self: &Checker, entry: &mut Vector<(u32, Held)>, live: &Vector<u32>): bool {
        let changed = false;
        for (const local of live) {
            const held = &self.held[*local as usize];
            if (held.isEmpty()) { continue; }
            let known = false;
            for (const item of entry.asMutSlice()) {
                if (item.0 != *local) { continue; }
                known = true;
                const outer = merge(&mut item.1.outer, &held.outer);
                const inner = merge(&mut item.1.inner, &held.inner);
                if (outer || inner) { changed = true; }
            }
            if (!known) {
                entry.push((*local, Held { outer: held.outer.clone(), inner: held.inner.clone() }));
                changed = true;
            }
        }
        return changed;
    }

    private function publish(self: &mut Checker, id: usize): bool {
        const known = &mut self.summaries[id];
        let changed = merge(&mut known.outer, &self.result.outer);
        if (merge(&mut known.inner, &self.result.inner)) { changed = true; }
        if (merge(&mut known.escapes, &self.result.escapes)) { changed = true; }
        for (const i of 0..self.result.flows.length) {
            if (merge(&mut known.flows[i], &self.result.flows[i])) { changed = true; }
        }
        return changed;
    }
}

// Replace parameter symbols by the loans of the arguments.
function translated(symbols: &Vector<u32>, values: &Vector<Held>): Vector<u32> {
    let out = Vector<u32>.new();
    for (const symbol of symbols) {
        const value = &values[(*symbol / 2) as usize];
        merge(&mut out, *symbol % 2 == 0 ? &value.outer : &value.inner);
    }
    return out;
}

// Operands an instruction reads, in order.
function listOperands(body: &Body, i: Instruction, out: &mut Vector<u32>): void {
    match (i.op) {
        Assign | Unary | Cast | MakeDyn | Branch | TrapUnless => { out.push(i.a); },
        Binary | CheckIndex => {
            out.push(i.a);
            out.push(i.b);
        },
        Slice => {
            out.push(i.a);
            out.push(i.b);
            out.push(i.c);
        },
        CallValue | CallMethod => {
            out.push(i.a);
            for (const n of 0..body.count(i.b)) { out.push(body.item(i.b, n)); }
        },
        Aggregate => { for (const n of 0..body.count(i.a)) { out.push(body.item(i.a, n)); } },
        Call | Intrinsic => { for (const n of 0..body.count(i.b)) { out.push(body.item(i.b, n)); } },
        MakeClosure => { for (const n of 0..body.count(i.c)) { out.push(body.item(i.c, n)); } },
        _ => {},
    }
}

// Check every function of a program.
export function checkOwnership(compiler: &mut Compiler): void {
    const count = compiler.instances.length;
    let checker = Checker {
        compiler: compiler,
        summaries: Vector.new(),
        report: false,
        blocks: Vector.new(),
        elements: Vector.new(),
        paths: Vector.new(),
        loans: Vector.new(),
        loanIds: Map.new(),
        parameters: 0,
        held: Vector.new(),
        active: Vector.new(),
        escaped: Vector.new(),
        result: emptySummary(0),
        tracked: Vector.new(),
        reported: Vector.new(),
    };
    for (const id of 0..count) {
        const parameters = checker.compiler.instances[id].parameters.length;
        checker.summaries.push(emptySummary(parameters));
    }
    // Summaries only grow, so this ends when loans stop flowing further.
    let pending = true;
    while (pending) {
        pending = false;
        for (const n of 0..count) {
            if (checkInstance(&mut checker, count - 1 - n, false)) { pending = true; }
        }
    }
    for (const id of 0..count) { checkInstance(&mut checker, id, true); }
}

function checkInstance(checker: &mut Checker, id: usize, report: bool): bool {
    const body = checker.compiler.instances[id].body.take();
    if (body == null) { return false; }
    const changed = checker.check(id, &body!, report);
    checker.compiler.instances[id].body = body;
    return changed;
}
