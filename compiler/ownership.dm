// Ownership checks: use after move, conflicting borrows, and references that
// outlive their target.
//
// Every local that can hold references has two sets of loans. `outer` holds
// the loans of the reference itself, and `inner` those of all references
// stored behind or inside it. A loan is live while a local that holds it is
// used later. Functions need no lifetime annotations, because each one gets
// a summary of how loans flow from its parameters to its result.
import { Kind } from "./ast.dm";
import { Compiler, InstanceKind, NO_METHOD } from "./compiler.dm";
import { Body, Instruction, Op, OperandKind, Projection, Step } from "./mir.dm";
import { Lent, threadsFor } from "./share.dm";
import { Severity } from "./source.dm";
import { EMPTY, SELF } from "./symbols.dm";
import { TypeKind, VOID } from "./types.dm";
import { pointerAdd } from "std/core/intrinsics";
import { replace } from "std/memory";
import { Atomic, Mutex } from "std/sync";
import { parallelFor, yieldNow } from "std/thread";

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
    // Whether the place can hold references itself.
    holds: bool;
    // Whether guards can change what the place holds.
    opens: bool;
    node: u32;
    // Where the same was borrowed again.
    latest: u32;
    // Previous loan of the same local, or NONE.
    next: u32;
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

// Symbols of each parameter.
const PARTS: u32 = 3;

// Effect of a call on loans. Parameter i has the symbol PARTS * i for its own
// reference, the next one for all references behind it, and the last one for
// those that stand behind another of these, such as the items of `list` in
// `struct Writer { list: &mut Vector<str>; }`. The captured variables of a
// closure follow its parameters, as if it received a mutable reference to each
// one. Each counts as two parameters. If it is a reference itself, the second
// stands for what it refers to and for the references behind that.
struct Summary {
    parameters: usize;
    outer: Vector<u32>;
    inner: Vector<u32>;
    // Symbols stored behind each symbol.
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

// Parameters that some function of a type passes on to where they live until
// the program ends. Whoever calls a function of that type has to expect it.
struct Escape {
    // Types of the parameters and the result.
    signature: Vector<u32>;
    // Numbers of parameters as in a summary.
    symbols: Vector<u32>;
}

// An error with notes about other places.
struct Found {
    position: usize;
    instance: u32;
    start: u32;
    end: u32;
    message: String;
    notes: Vector<(u32, String)>;
}

struct Checker {
    compiler: &Compiler;
    // Summaries of all functions. Other threads only write those that this
    // one does not read yet.
    summaries: *mut Summary;
    escapes: &Vector<Escape>;
    // Errors, and the position in the order of functions that each belongs to.
    log: Vector<Found>;
    position: usize;
    // State of the function being checked
    instance: u32;
    report: bool;
    blocks: Vector<Block>;
    elements: Vector<Element>;
    paths: Vector<Path>;
    loans: Vector<Loan>;
    loanIds: Map<u64, u32>;
    parameters: u32;
    // Types of the captured variables of a closure, and whether it changes
    // them. Their references are locals after those of the body.
    captures: Vector<u32>;
    changed: Vector<bool>;
    // The node of the current instruction.
    current: u32;
    // Loans held by each local.
    held: Vector<Held>;
    active: Vector<u32>;
    escaped: Vector<u32>;
    result: Summary;
    tracked: Vector<bool>;
    // Locals that can hold references to themselves.
    knotted: Vector<bool>;
    // Symbols that the function stores behind others, and whether one was found
    // since the loans were followed.
    mixed: Vector<bool>;
    mixes: bool;
    // Newest loan of each local, or NONE.
    borrowed: Vector<u32>;
    // Operands that each instruction reads, as ranges of one list.
    operandStarts: Vector<u32>;
    operandList: Vector<u32>;
    // Locals that are used for the last time by an instruction, in reverse
    // order and with one range for each block.
    deaths: Vector<(usize, u32)>;
    deathStarts: Vector<usize>;
    // Moves that were already part of an error.
    reported: Vector<u32>;
}

// Rows of bits, one row for each block and one bit for each local.
struct BitTable {
    words: Vector<u64>;
    width: usize;

    function new(rows: usize, bits: usize): BitTable {
        const width = (bits + 63) / 64;
        let words = Vector<u64>.new();
        words.resize(rows * width, 0);
        return BitTable { words: words, width: width };
    }

    function reset(self: &mut BitTable): void {
        for (const word of self.words.asMutSlice()) { *word = 0; }
    }

    function has(self: &BitTable, row: usize, bit: u32): bool {
        return (self.words[row * self.width + (bit / 64) as usize] >> (bit % 64) & 1) == 1;
    }

    // Returns whether the bit was clear.
    function set(self: &mut BitTable, row: usize, bit: u32): bool {
        const word = &mut self.words[row * self.width + (bit / 64) as usize];
        const mask = 1 as u64 << (bit % 64);
        const isNew = (*word & mask) == 0;
        *word |= mask;
        return isNew;
    }

    function clear(self: &mut BitTable, row: usize, bit: u32): void {
        self.words[row * self.width + (bit / 64) as usize] &= ~(1 as u64 << (bit % 64));
    }

    // Add the bits of one row to another, except those in a second table.
    // Returns whether the row grew.
    function flow(self: &mut BitTable, from: usize, to: usize, except: &BitTable): bool {
        let changed = false;
        for (const i of 0..self.width) {
            const added = self.words[from * self.width + i] & ~except.words[to * self.width + i];
            const word = &mut self.words[to * self.width + i];
            if ((added & ~*word) != 0) {
                *word |= added;
                changed = true;
            }
        }
        return changed;
    }

    // Add a row of another table to the first row.
    function join(self: &mut BitTable, other: &BitTable, row: usize): void {
        for (const i of 0..self.width) { self.words[i] |= other.words[row * self.width + i]; }
    }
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
    for (const _ of 0..parameters * PARTS as usize) { flows.push(Vector.new()); }
    return Summary { parameters: parameters, outer: Vector.new(), inner: Vector.new(), flows: flows, escapes: Vector.new() };
}

extend Checker {
    private function new(compiler: &Compiler, summaries: *mut Summary, escapes: &Vector<Escape>): Checker {
        return Checker {
            compiler: compiler,
            summaries: summaries,
            escapes: escapes,
            captures: Vector.new(),
            changed: Vector.new(),
            current: 0,
            log: Vector.new(),
            position: 0,
            instance: 0,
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
            knotted: Vector.new(),
            mixed: Vector.new(),
            mixes: false,
            borrowed: Vector.new(),
            operandStarts: Vector.new(),
            operandList: Vector.new(),
            deaths: Vector.new(),
            deathStarts: Vector.new(),
        };
    }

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
        self.captures.clear();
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
                    root = body.locals.length as u32 + step.index;
                    while (self.captures.length <= step.index as usize) { self.captures.push(VOID); }
                    self.captures[step.index] = step.type;
                    self.elements.push(Element { kind: Part.Exclusive, index: 0 });
                } else if (step.kind == Projection.Dereference || step.kind == Projection.Index && (isView || kind == TypeKind.Pointer)) {
                    const isPointer = kind == TypeKind.Pointer;
                    if (isPointer) { isRaw = true; }
                    const exclusive = self.compiler.types.isMutable(type);
                    self.elements.push(Element { kind: isPointer ? Part.Raw : exclusive ? Part.Exclusive : Part.Shared, index: 0 });
                    if (step.kind == Projection.Index) { self.elements.push(Element { kind: Part.Index, index: knownIndex(body, step) }); }
                } else {
                    const part = match (step.kind) { Field => Part.Field, Payload => Part.Payload, _ => Part.Index };
                    const index = part == Part.Index ? knownIndex(body, step) : step.index + step.variant * 65536;
                    self.elements.push(Element { kind: part, index: index });
                }
                type = step.type;
            }
            const count = self.elements.length as u32 - first;
            self.paths.push(Path { root: root, first: first, count: count, isGlobal: place.isGlobal, isRaw: isRaw });
        }
    }

    // Find the captured variables that a closure changes.
    private function findChanges(self: &mut Checker, body: &Body): void {
        self.changed.clear();
        self.changed.resize(self.captures.length, false);
        if (self.captures.isEmpty()) { return; }
        for (const i of &body.code) {
            const id = if (i.op == Op.Borrow) { i.kind == 1 ? i.a : 0 } else { i.dest };
            if (id == 0) { continue; }
            const path = self.paths[id as usize];
            if (!path.isGlobal && path.root as usize >= body.locals.length) { self.changed[path.root as usize - body.locals.length] = true; }
        }
    }

    private function buildOperands(self: &mut Checker, body: &Body): void {
        self.operandStarts.clear();
        self.operandList.clear();
        for (const i of &body.code) {
            self.operandStarts.push(self.operandList.length as u32);
            listOperands(body, *i, &mut self.operandList);
        }
        self.operandStarts.push(self.operandList.length as u32);
    }

    private function operandsOf(self: &Checker, at: usize): []u32 {
        return self.operandList[self.operandStarts[at]..self.operandStarts[at + 1]];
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
            if (a.kind != b.kind) { return false; }
            // An index that is not known can be any other.
            if (a.index != b.index && (a.kind != Part.Index || a.index != 0 && b.index != 0)) { return false; }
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
                for (const i of block.first..block.end) { self.moveStep(body, i, &mut state, &mut origins, false); }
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
            for (const i of block.first..block.end) { self.moveStep(body, i, &mut state, &mut origins, true); }
        }
    }

    // Apply one instruction to the set of moved places.
    private function moveStep(
        self: &mut Checker, body: &Body, at: usize, state: &mut Vector<u32>, origins: &mut Map<u32, u32>, report: bool,
    ): void {
        const i = body.code[at];
        if (i.op == Op.Empty) {
            merge(state, [i.dest]);
            origins.set(i.dest, i.node);
            return;
        }
        if (state.isEmpty() && !report && i.dest == 0 && self.operandsOf(at).isEmpty()) { return; }
        for (const n of self.operandStarts[at]..self.operandStarts[at + 1]) {
            const operand = body.operand(self.operandList[n]);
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
            self.fail(node, `${name} may not have a value yet`);
            return;
        }
        self.fail(node, `${name} was moved and can no longer be used`);
        if (origin != null && self.compiler.advanced.has(origin!)) {
            self.note(*origin!, "this takes the whole iterator, write '&mut' before it to go on with the other items later, or copy it with 'clone()'");
            return;
        }
        if (origin == null) { return; }
        const place = *origin! == node ? "it was moved here in an earlier loop iteration" : "it was moved here";
        self.note(*origin!, &`${place}${self.lookHint(*origin!)}`);
    }

    // `match (value)` and `value is Some(part)` take the value apart.
    private function lookHint(self: &Checker, node: u32): String {
        const ast = &self.compiler.ast;
        const isTaken = ast.nodes.iterate().some((n) => (n.kind == Kind.Match || n.kind == Kind.Is) && n.a == node);
        return isTaken ? `, write '&${self.compiler.sourceText(node)}' to only look at it` : String.new();
    }

    private function note(self: &mut Checker, node: u32, message: str): void {
        self.log[self.log.length - 1].notes.push((node, String.from(message)));
    }

    private function fail(self: &mut Checker, node: u32, message: String): void {
        const at = self.compiler.ast.get(node);
        self.log.push(Found { position: self.position, instance: self.instance, start: at.start, end: at.end, message: message, notes: Vector.new() });
    }

    // Name a path for diagnostics.
    private function describe(self: &Checker, body: &Body, path: Path): String {
        if (!path.isGlobal && path.root as usize >= body.locals.length) { return String.from("a captured value"); }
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
        return (self.parameters + self.captures.length as u32 * 2) * PARTS;
    }

    // The first symbol of a captured variable.
    private function symbolOf(self: &Checker, capture: usize): u32 {
        return (self.parameters + capture as u32 * 2) * PARTS;
    }

    // The type of a local, or of a captured variable.
    private function typeAt(self: &Checker, body: &Body, local: u32): u32 {
        const count = body.locals.length;
        return local as usize < count ? body.locals[local].type : self.captures[local as usize - count];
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

    private function loan(self: &mut Checker, key: u64, path: Path, type: u32, exclusive: bool, node: u32): u32 {
        const known = self.loanIds.get(key);
        if (known != null) {
            const id = *known!;
            if (self.report) { self.loans[(id - self.firstLoan()) as usize].latest = node; }
            return id;
        }
        const index = self.loans.length as u32;
        const next = path.isGlobal ? NONE : replace(&mut self.borrowed[path.root], index);
        const holds = self.compiler.shapes.holdsBorrow(type);
        const opens = holds && self.compiler.shapes.opens(type);
        self.loans.push(Loan { path: path, exclusive: exclusive, holds: holds, opens: opens, node: node, latest: node, next: next });
        const id = self.firstLoan() + index;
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
        if (!self.compiler.shapes.holdsBorrow(type)) { return Held.empty(); }
        if (!self.isReference(type)) { return Held { outer: Vector.new(), inner: held.all() }; }
        const kind = self.compiler.types.kind(type);
        const deep = kind == TypeKind.Function
            || kind != TypeKind.Str && self.compiler.shapes.holdsBorrow(self.compiler.types.argument(type, 0));
        if (!deep) { return Held { outer: held.outer, inner: Vector.new() }; }
        return kind == TypeKind.Function ? held : self.separate(held);
    }

    // A reference that comes out of another value starts with every loan of
    // that value both for itself and for what is behind it. A place cannot
    // hold references to itself, so the loan of the place that the reference
    // points into is not behind it as well.
    private function separate(self: &Checker, held: Held): Held {
        const first = self.firstLoan();
        let holders: usize = 0;
        for (const id of &held.outer) {
            if (*id == self.unknownReference() || *id == self.unknownValue()) { return held; }
            if (*id >= first && self.loans[(*id - first) as usize].holds) { holders += 1; }
        }
        // The reference can point into any of these places, and one of them
        // can hold references to another.
        if (holders > 1) { return held; }
        let own = Vector<u32>.new();
        for (const id of &held.outer) {
            if (*id < first) { continue; }
            const loan = self.loans[(*id - first) as usize];
            if (holders == 1 && !loan.holds || loan.path.isGlobal) { continue; }
            if (!self.knotted[loan.path.root]) { own.push(*id); }
        }
        let inner = held.inner;
        inner.retain((id) => !own.contains(id));
        const symbol = self.entryOf(&held.outer);
        if (symbol != null) { inner.retain((id) => *id != symbol!); }
        return Held { outer: held.outer, inner: inner };
    }

    // The symbol of the only references that loans lead through, if all come
    // from one parameter. It does not stand for what is behind them.
    private function entryOf(self: &Checker, loans: &Vector<u32>): u32 | null {
        const first = self.firstLoan();
        let owner = NONE;
        let isDirect = false;
        for (const id of loans) {
            if (*id >= self.symbols() || *id % PARTS == 2) { continue; }
            if (owner != NONE && owner != *id / PARTS) { return null; }
            owner = *id / PARTS;
            if (*id % PARTS == 0) { isDirect = true; }
        }
        const symbol = owner == NONE ? NONE : owner * PARTS + (isDirect ? 0 : 1);
        if (owner >= self.parameters || self.mixed[symbol]) { return null; }
        for (const id of loans) {
            if (*id < first) { continue; }
            const loan = self.loans[(*id - first) as usize];
            // A variable that holds such a reference leads to it.
            const isOwn = loan.path.root == owner + 1 && loan.path.count > 0 && self.element(loan.path, 0).kind == Part.Exclusive;
            if (loan.holds && !isOwn) { return null; }
        }
        return symbol;
    }

    // Remember symbols that are stored behind others, so that these can lead to
    // them as well.
    private function noteMixed(self: &mut Checker, symbols: &Vector<u32>): void {
        for (const symbol of symbols) {
            if (*symbol % PARTS == 2 || *symbol >= self.parameters * PARTS || self.mixed[*symbol]) { continue; }
            self.mixed[*symbol] = true;
            self.mixes = true;
        }
    }

    // Remember locals that can hold references to themselves.
    private function noteKnot(self: &mut Checker, local: u32, loans: []u32): void {
        const first = self.firstLoan();
        for (const id of loans) {
            if (*id >= first && self.loans[(*id - first) as usize].path.root == local) { self.knotted[local] = true; }
        }
    }

    // Loans held by the value in a place.
    private function valueAt(self: &mut Checker, path: Path, type: u32): Held {
        if (path.isGlobal) { return Held.empty(); }
        if (path.isRaw) {
            const unknown = self.unknownValue();
            return self.fit(type, Held { outer: Vector.from([unknown]), inner: Vector.from([unknown]) });
        }
        if (!self.compiler.shapes.holdsBorrow(type)) { return Held.empty(); }
        const root = &self.held[path.root as usize];
        if (path.count == 0) { return self.fit(type, Held { outer: root.outer.clone(), inner: root.inner.clone() }); }
        let inner = root.inner.clone();
        // A captured reference does not refer to itself, unless the closure did that.
        const locals = self.held.length - self.captures.length;
        const capture = path.root as usize - locals.min(path.root as usize);
        const isApart = path.root as usize >= locals && self.isReference(self.captures[capture]) && !self.knotted[path.root];
        const symbol = isApart ? self.symbolOf(capture) : 0;
        if (isApart && path.count == 1) {
            let outer = root.inner.clone();
            outer.retain((id) => *id != symbol + PARTS + 1 && *id != symbol + PARTS + 2);
            inner.retain((id) => *id != symbol + PARTS);
            return self.fit(type, Held { outer, inner });
        }
        for (const index of 1..path.count) {
            // A reference inside of the value leads on, as if it was copied first.
            const kind = self.element(path, index).kind;
            if (kind != Part.Shared && kind != Part.Exclusive) { continue; }
            if (isApart && index == 1) { inner.retain((id) => *id != symbol + PARTS); }
            inner = self.separate(Held { outer: inner.clone(), inner: inner }).inner;
        }
        return self.fit(type, Held { outer: inner.clone(), inner: inner });
    }

    private function isReader(self: &Checker, type: u32): bool {
        const kind = self.compiler.types.kind(type);
        return (kind == TypeKind.Slice || kind == TypeKind.Reference) && !self.compiler.types.isMutable(type);
    }

    // Read an operand and return its loans. Copying a mutable reference
    // borrows its target again, and a conversion for readers leaves it to others
    // as well.
    private function read(self: &mut Checker, body: &Body, id: u32, isShared: bool, node: u32): Held {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Copy && operand.kind != OperandKind.Move) { return Held.empty(); }
        const path = self.paths[operand.value as usize];
        const isMove = operand.kind == OperandKind.Move;
        self.access(body, path, isMove, false, node);
        let held = self.valueAt(path, operand.type);
        if (isMove && path.count == 0 && !path.isGlobal) { self.assignLocal(path.root, Held.empty()); }
        const kind = self.compiler.types.kind(operand.type);
        const isView = kind == TypeKind.Reference || kind == TypeKind.Slice;
        const isTemporary = !path.isGlobal && path.count == 0 && path.root as usize < body.locals.length && body.locals[path.root as usize].temporary;
        if (isView && self.compiler.types.isMutable(operand.type) && !isTemporary && !path.isGlobal && !path.isRaw) {
            const target = self.extended(path);
            self.access(body, target, !isShared, false, node);
            const loan = self.loan(id as u64 << 32, target, self.compiler.types.argument(operand.type, 0), !isShared, node);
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
        self.noteKnot(local, &held.outer);
        self.noteKnot(local, &held.inner);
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
        if (loans.length == 0 || !self.compiler.shapes.holdsBorrow(self.typeAt(body, local))) { return; }
        const wasEmpty = self.held[local as usize].isEmpty();
        merge(&mut self.held[local as usize].inner, loans);
        self.noteKnot(local, loans);
        if (wasEmpty) { self.active.push(local); }
    }

    // Record that loans are stored behind other loans, by a function that gets
    // a shared reference, or by anything else.
    private function storeBehind(self: &mut Checker, body: &Body, targets: []u32, loans: []u32, isShared: bool): void {
        if (loans.length == 0) { return; }
        const first = self.firstLoan();
        for (const target of targets) {
            if (*target < self.symbols()) {
                // Nobody can store anything behind a `str`, for example.
                const owner = *target / PARTS;
                const isCapture = owner >= self.parameters;
                const type = isCapture ? self.captures[(owner - self.parameters) / 2] : body.locals[owner + 1].type;
                // The captured variable itself, and not what it refers to.
                const isVariable = isCapture && (owner - self.parameters) % 2 == 0;
                const isOwn = isVariable && *target % PARTS == 0;
                if (isOwn && !self.compiler.shapes.holdsBorrow(type)) { continue; }
                // Nor behind a reference to a value that holds no references.
                const isPointed = !isVariable && self.compiler.types.kind(type) == TypeKind.Reference;
                if (isPointed && !self.compiler.shapes.holdsBorrow(self.compiler.types.argument(type, 0))) { continue; }
                if (!isShared && !isOwn && !self.compiler.shapes.canChange(type) && !self.compiler.shapes.opens(type)) { continue; }
                self.outlive(loans);
                let symbols = Vector<u32>.new();
                for (const loan of loans) { if (*loan < self.symbols()) { symbols.push(*loan); } }
                if (isCapture && self.report && !body.resumable && symbols.iterate().some((symbol) => *symbol / PARTS < self.parameters)) {
                    self.fail(self.current, String.from("a closure cannot keep a reference that it receives as an argument"));
                }
                self.noteMixed(&symbols);
                merge(&mut self.result.flows[*target as usize], &symbols);
            } else if (*target < first) {
                self.storeUnknown(body, loans);
            } else {
                const loan = self.loans[(*target - first) as usize];
                // A guard gives write access to what it only shares.
                const isOpen = loan.exclusive || !isShared && loan.opens;
                if (isOpen && !loan.path.isGlobal) { self.addInner(loan.path.root, body, loans); }
            }
        }
    }

    // Unsafe code, such as that of a Cell, can also store something behind a
    // shared reference.
    private function storeShared(self: &mut Checker, body: &Body, targets: []u32, loans: []u32): void {
        const first = self.firstLoan();
        for (const target of targets) {
            if (*target < first) { continue; }
            const loan = self.loans[(*target - first) as usize];
            if (!loan.exclusive && !loan.path.isGlobal) { self.addInner(loan.path.root, body, loans); }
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
        if (path.isGlobal) {
            self.outliveAll(&kept.all());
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
            self.storeUnknown(body, &loans);
            return;
        }
        self.addInner(path.root, body, &loans);
        let index = path.count;
        while (index > 0) {
            index -= 1;
            if (self.element(path, index).kind != Part.Exclusive) { continue; }
            const root = &self.held[path.root as usize];
            const targets = index == 0 ? root.outer.clone() : root.inner.clone();
            self.storeBehind(body, &targets, &loans, false);
            return;
        }
    }

    // Loans of places behind a reference in a local. They refer to the old
    // target, so they end when the local gets a new value.
    private function loansThrough(self: &Checker, local: u32): Vector<u32> {
        let out = Vector<u32>.new();
        let next = self.borrowed[local];
        while (next != NONE) {
            const n = next;
            next = self.loans[n].next;
            const path = self.loans[n].path;
            if (path.isRaw) { continue; }
            for (const i of 0..path.count) {
                const kind = self.element(path, i).kind;
                if (kind != Part.Shared && kind != Part.Exclusive) { continue; }
                out.push(self.firstLoan() + n);
                break;
            }
        }
        return out;
    }

    // Unsafe code stored a value through a pointer. Assume that it belongs to
    // `self`, or to every mutable parameter of a plain function. What a plain
    // function returns can hold it too, and so can something that a method
    // makes without changing `self`, such as a value in an arena.
    private function storeUnknown(self: &mut Checker, body: &Body, loans: []u32): void {
        const symbols = self.exported(body, loans);
        if (symbols.length == 0) { return; }
        const types = &self.compiler.types;
        const isMethod = self.isMethod(body);
        for (const i of 0..(isMethod ? 1 as u32 : self.parameters)) {
            const type = body.locals[i as usize + 1].type;
            const changes = types.kind(type) == TypeKind.Reference && types.isMutable(type);
            if (isMethod || changes) {
                merge(&mut self.result.flows[i * PARTS], &symbols);
                // The pointer can also lead through a reference in there.
                const isDeep = types.kind(type) == TypeKind.Reference && self.compiler.shapes.canChange(types.argument(type, 0));
                if (isDeep) { merge(&mut self.result.flows[i * PARTS + 1], &symbols); }
                self.noteMixed(&symbols);
            }
            if (isMethod && changes) { return; }
        }
        if (self.compiler.shapes.holdsBorrow(body.result)) { merge(&mut self.result.inner, &symbols); }
    }

    private function isMethod(self: &Checker, body: &Body): bool {
        return self.parameters > 0 && body.locals[1].name == SELF;
    }

    // Accesses

    // Check a read or write against live loans. A shallow write replaces a
    // place without touching what references in it point to.
    private function access(self: &mut Checker, body: &Body, path: Path, write: bool, shallow: bool, node: u32): void {
        if (path.isGlobal || !self.canConflict(path, write, shallow)) { return; }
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
                        // A borrow that outlives the function is the mistake, and not
                        // what happens to the variable afterwards.
                        const isLost = isEscape && write && path.count == 0 && loan.path.count == 0;
                        if (isLost) { self.tooShort(body, path, loan.node); } else { self.reportConflict(body, path, loan, write, node); }
                        return;
                    }
                }
            }
        }
    }

    // Whether any loan of this function would conflict if it were live. Most
    // accesses end here.
    private function canConflict(self: &Checker, path: Path, write: bool, shallow: bool): bool {
        let next = self.borrowed[path.root];
        while (next != NONE) {
            const loan = self.loans[next];
            if ((write || loan.exclusive) && self.conflicts(path, loan, shallow)) { return true; }
            next = loan.next;
        }
        return false;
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
        const action = write ? "changed, moved, or mutably borrowed" : "used";
        const kind = loan.exclusive ? "mutably borrowed" : "borrowed";
        self.fail(node, `${name} cannot be ${action} while it is ${kind}`);
        if (loan.latest != node) { self.note(loan.latest, "it is borrowed here"); }
        self.noteHolder(body, path, loan.node);
    }

    // Name the variable that keeps a borrow for later, unless the borrow is
    // part of its declaration.
    private function noteHolder(self: &mut Checker, body: &Body, path: Path, node: u32): void {
        const first = self.firstLoan();
        const start = self.compiler.ast.get(node).start;
        for (const index of &self.active) {
            if (*index == path.root || *index as usize >= body.locals.length) { continue; }
            const local = body.locals[*index];
            if (local.name == EMPTY || local.node == 0 || *index <= body.parameters) { continue; }
            const keeps = self.held[*index].all().iterate().some((id) => *id >= first && self.loans[(*id - first) as usize].node == node);
            if (!keeps) { continue; }
            const at = self.compiler.ast.get(local.node).start;
            // A borrow in the same line explains itself.
            if (at > start || !self.compiler.sources.textOf(at, start).contains("\n")) { continue; }
            return self.note(local.node, `'${self.compiler.text(local.name)}' can still hold the borrow`);
        }
    }

    private function tooShort(self: &mut Checker, body: &Body, path: Path, node: u32): void {
        const name = self.describe(body, path);
        self.fail(node, `${name} does not live long enough for this borrow`);
        const type = body.locals[path.root as usize].type;
        if (path.count == 0 && self.compiler.types.isOwnedFunction(type)) {
            self.note(node, "the type of a function that owns its captures is written `move (A) => B`");
        }
        const n = self.compiler.ast.get(node);
        if (n.kind == Kind.Async && n.c == 0) { self.note(node, "'async move' makes a future that owns what it uses"); }
        if (n.kind == Kind.Closure && n.d == 0 && path.count == 0) { self.note(node, "'move' before the parameters makes a function that owns what it uses"); }
        self.noteHolder(body, path, node);
    }

    // A local goes out of scope.
    private function endLocal(self: &mut Checker, body: &Body, local: u32, node: u32): void {
        const path = Path { root: local, first: 0, count: 0, isGlobal: false, isRaw: false };
        self.assignLocal(local, Held.empty());
        if (!self.report || !self.canConflict(path, true, true)) { return; }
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

    private function step(self: &mut Checker, body: &Body, at: usize, dying: []u32): void {
        const i = body.code[at];
        self.current = i.node;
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
                if (self.report) { self.dropLocal(body, path, i.kind == 1, i.node); }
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
                if (self.report && !body.resumable) { self.checkReturned(&outer, &inner, i.node); }
                return;
            },
            _ => {},
        }
        const (first, end) = (self.operandStarts[at], self.operandStarts[at + 1]);
        // As in `first(items)` for a `[]mut T`, when the function takes a `[]T`.
        const isShared = i.op == Op.Cast && self.isReader(body.place(i.dest).type);
        let values = Vector<Held>.withCapacity((end - first) as usize);
        for (const n of first..end) {
            const id = self.operandList[n];
            values.push(self.read(body, id, isShared, i.node));
        }
        let held = Held.empty();
        match (i.op) {
            Call => { held = self.applySummary(body, i.a, &values); },
            CallMethod => {
                // The method can be that of any type behind such a reference.
                const type = self.compiler.types.argument(body.operand(i.a).type, 0);
                for (const table of 0..self.compiler.tables.length) {
                    const method = self.compiler.methodOf(table, type, i.c);
                    if (method == null) { continue; }
                    const some = self.applySummary(body, method!, &values);
                    merge(&mut held.outer, &some.outer);
                    merge(&mut held.inner, &some.inner);
                }
            },
            CallValue => {
                // Nothing is known about the callee, so its result can hold
                // everything it receives, and mutable arguments can store
                // the others. Closures never keep their arguments.
                let all = Vector<u32>.new();
                for (const value of &values) { merge(&mut all, &value.all()); }
                if (i.c == 1) {
                    // The result cannot refer to a function that runs once itself.
                    all = values[0].inner.clone();
                    for (const value of &values[1..]) { merge(&mut all, &value.all()); }
                }
                for (const n of 0..values.length) {
                    const type = body.operand(self.operandList[first as usize + n]).type;
                    if (self.compiler.types.kind(type) != TypeKind.Reference || !self.compiler.types.isMutable(type)) { continue; }
                    if (!self.compiler.shapes.holdsBorrow(self.compiler.types.argument(type, 0))) { continue; }
                    let given = Vector<u32>.new();
                    for (const m of 0..values.length) { if (m != n) { merge(&mut given, &values[m].all()); } }
                    const targets = self.targetsOf(&values[n], type);
                    self.storeBehind(body, &targets, &given, false);
                }
                held = Held { outer: all.clone(), inner: all };
                if (!self.escapes.isEmpty()) {
                    const signature = self.compiler.types.argumentList(body.operand(i.a).type);
                    const escapes = self.escapes;
                    for (const escape of escapes) {
                        if (escape.signature != signature) { continue; }
                        // The first value is the function.
                        for (const symbol of &escape.symbols) {
                            const value = &values[*symbol / PARTS + 1];
                            self.outliveAll(*symbol % PARTS == 0 ? &value.outer : &value.inner);
                        }
                    }
                }
            },
            Intrinsic => {
                if (self.compiler.text(i.a) == "requireStatic") { self.outliveAll(&values[0].inner); }
                const reference = self.unknownReference();
                const value = self.unknownValue();
                if (i.kind == 1) {
                    // The parts of an array that is taken apart.
                    held = values[0].clone();
                } else if (i.dest != 0) {
                    held = Held { outer: Vector.from([reference]), inner: Vector.from([value]) };
                }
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
        if (i.op == Op.MakeClosure) { self.applyCaptures(body, i, &values); }
        if (i.op == Op.MakeClosure && self.compiler.types.isDetached(body.place(i.dest).type)) {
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
        if (path.isRaw) {
            let outer = Vector.from([self.unknownReference()]);
            if (exclusive) { merge(&mut outer, &self.sharedSource(path)); }
            return Held { outer: outer, inner: inner };
        }
        let outer = Vector<u32>.new();
        let index = path.count;
        let shared = false;
        while (index > 0) {
            index -= 1;
            const kind = self.element(path, index).kind;
            if (kind != Part.Shared && kind != Part.Exclusive) { continue; }
            const root = &self.held[path.root as usize];
            merge(&mut outer, index == 0 ? &root.outer : &root.inner);
            if (kind == Part.Shared) {
                shared = true;
                break;
            }
        }
        // Data behind a shared reference cannot change, so it needs no loan.
        if (!shared) {
            const loan = self.loan(place as u64 | (exclusive ? 1 as u64 << 63 : 0), path, type, exclusive, node);
            merge(&mut outer, [loan]);
        }
        return Held { outer: outer, inner: inner };
    }

    // Loans of the shared reference that leads to a raw pointer. Unsafe code
    // that changes something this way, such as that of a lock, changes the
    // place behind the reference.
    private function sharedSource(self: &Checker, path: Path): Vector<u32> {
        let found = Vector<u32>.new();
        if (path.isGlobal) { return found; }
        for (const i of 0..path.count) {
            const kind = self.element(path, i).kind;
            if (kind == Part.Raw) { break; }
            if (kind == Part.Exclusive) { found.clear(); }
            if (kind != Part.Shared) { continue; }
            const root = &self.held[path.root as usize];
            found = i == 0 ? root.outer.clone() : root.inner.clone();
        }
        return found;
    }

    private function dropLocal(self: &mut Checker, body: &Body, path: Path, replaced: bool, node: u32): void {
        if (path.isGlobal || !self.canConflict(path, true, true)) { return; }
        const first = self.firstLoan();
        for (const n of 0..self.active.length) {
            const local = self.active[n];
            if (local == path.root) { continue; }
            for (const id of &self.held[local as usize].all()) {
                if (*id < first) { continue; }
                const loan = self.loans[(*id - first) as usize];
                if (!self.conflicts(path, loan, true)) { continue; }
                if (replaced) { self.reportConflict(body, path, loan, true, node); } else { self.tooShort(body, path, loan.node); }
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
            // parameter of a plain function. It can also come from what they
            // hold, such as the slice in an iterator.
            const isMethod = self.isMethod(body);
            for (const i of 0..(isMethod ? 1 as u32 : self.parameters)) {
                const direct = self.isReference(body.locals[i as usize + 1].type);
                if (isReference && direct) { merge(&mut out, [i * PARTS]); }
                merge(&mut out, [i * PARTS + 1, i * PARTS + 2]);
            }
        }
        return out;
    }

    // Loans of the places that a reference argument lets a callee change.
    private function targetsOf(self: &Checker, held: &Held, type: u32): Vector<u32> {
        const isReference = self.isReference(type);
        const inner = isReference && self.compiler.types.kind(type) != TypeKind.Str && self.compiler.types.kind(type) != TypeKind.Function
            ? self.compiler.types.argument(type, 0) : type;
        return isReference && !self.compiler.shapes.canChange(inner) ? held.outer.clone() : held.all();
    }

    private function summary(self: &Checker, id: u32): &Summary {
        return unsafe { &*pointerAdd(self.summaries, id as usize) };
    }

    // Replace parameter symbols by the loans of the arguments.
    private function translated(self: &Checker, symbols: &Vector<u32>, values: &Vector<Held>): Vector<u32> {
        let out = Vector<u32>.new();
        for (const symbol of symbols) {
            const value = &values[(*symbol / PARTS) as usize];
            const part = *symbol % PARTS;
            if (part == 2) {
                // All of them are already there.
                if (symbols.contains(&(*symbol - 1))) { continue; }
                merge(&mut out, &self.separate(Held { outer: value.inner.clone(), inner: value.inner.clone() }).inner);
            } else {
                merge(&mut out, part == 0 ? &value.outer : &value.inner);
            }
        }
        return out;
    }

    private function applySummary(self: &mut Checker, body: &Body, id: u32, values: &Vector<Held>): Held {
        const kind = self.compiler.instances[id as usize].kind;
        if (kind == InstanceKind.Foreign) {
            let all = Vector<u32>.new();
            for (const value of values) { merge(&mut all, &value.all()); }
            return Held { outer: all.clone(), inner: all };
        }
        const outer = self.translated(&self.summary(id).outer, values);
        const inner = self.translated(&self.summary(id).inner, values);
        for (const symbol of 0..values.length * PARTS as usize) {
            const flow = self.translated(&self.summary(id).flows[symbol], values);
            if (flow.length == 0) { continue; }
            const value = &values[symbol / PARTS as usize];
            const type = self.compiler.instances[id as usize].parameters[symbol / PARTS as usize];
            const isInner = symbol % PARTS as usize != 0;
            // What a reference leads to is stored apart from what is behind
            // other references in there.
            const targets = isInner || !self.isReference(type) ? value.all() : value.outer.clone();
            const isShared = self.compiler.types.kind(type) == TypeKind.Reference && !self.compiler.types.isMutable(type);
            self.storeBehind(body, &targets, &flow, isShared);
            if (isShared) { self.storeShared(body, isInner ? &value.inner : &value.outer, &flow); }
        }
        self.outliveAll(&self.translated(&self.summary(id).escapes, values));
        return Held { outer: outer, inner: inner };
    }

    // What a closure does with its captured variables can happen at any time
    // after it was made.
    private function applyCaptures(self: &mut Checker, body: &Body, i: Instruction, captured: &Vector<Held>): void {
        const parameters = self.summary(i.a).parameters;
        const count = self.summary(i.a).flows.length;
        const own = parameters * PARTS as usize;
        if (count == own) { return; }
        const isOwned = i.kind == 1;
        let values = Vector<Held>.new();
        for (const _ of 0..parameters) { values.push(Held.empty()); }
        for (const value of captured) {
            values.push(isOwned ? Held { outer: Vector.new(), inner: value.all() } : value.clone());
            values.push(isOwned ? value.clone() : self.separate(Held { outer: value.inner.clone(), inner: value.inner.clone() }));
        }
        for (const symbol of own..count) {
            const flow = self.translated(&self.summary(i.a).flows[symbol], &values);
            if (flow.isEmpty()) { continue; }
            const value = &values[symbol / PARTS as usize];
            const isInner = symbol % PARTS as usize != 0;
            const index = symbol / PARTS as usize - parameters;
            const isVariable = index % 2 == 0;
            // What stays in a closure that owns its variables is a part of it.
            if (isOwned && isVariable && !isInner) { continue; }
            const given = body.operand(body.item(i.c, (index / 2) as u32)).type;
            const type = isVariable || isOwned ? given : self.compiler.types.argument(given, 0);
            const targets = isInner ? value.all() : isVariable ? self.targetsOf(value, type) : value.outer.clone();
            const isShared = self.compiler.types.kind(type) == TypeKind.Reference && !self.compiler.types.isMutable(type);
            self.storeBehind(body, &targets, &flow, isShared && !isOwned);
            if (isShared) { self.storeShared(body, isInner ? &value.inner : &value.outer, &flow); }
        }
        self.outliveAll(&self.translated(&self.summary(i.a).escapes, &values));
    }

    // A closure can be called again while its last result is still used, so
    // that result must not refer to something that the closure changes.
    private function checkReturned(self: &mut Checker, outer: &Vector<u32>, inner: &Vector<u32>, node: u32): void {
        for (const k of 0..self.captures.length) {
            const symbol = self.symbolOf(k);
            if (!self.changed[k] || !outer.contains(&symbol) && !inner.contains(&symbol)) { continue; }
            self.fail(node, String.from("a closure cannot return a reference to a captured variable that it changes"));
            return;
        }
    }

    // Liveness

    // Collect the locals an instruction uses and the one it replaces.
    private function usesOf(self: &mut Checker, body: &Body, at: usize, uses: &mut Vector<u32>): u32 {
        const i = body.code[at];
        let defined = NONE;
        for (const id of self.operandsOf(at)) {
            const operand = body.operand(*id);
            if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) { self.addUse(self.paths[operand.value as usize], uses); }
        }
        match (i.op) {
            Borrow | Tag => { self.addUse(self.paths[i.a as usize], uses); },
            Return => { uses.push(0); },
            End => { defined = i.a; },
            Drop => {
                const path = self.paths[i.dest as usize];
                if (self.compiler.shapes.dropUses(body.place(i.dest).type)) { self.addUse(path, uses); }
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
        if (!path.isGlobal && self.tracked[path.root as usize]) { uses.push(path.root); }
    }

    // Compute the live tracked locals at the start of every block, and the
    // last uses within each one.
    private function liveness(self: &mut Checker, body: &Body): BitTable {
        const count = self.blocks.length;
        const locals = body.locals.length + self.captures.length;
        let uses = Vector<u32>.new();
        // What each instruction uses and defines.
        let starts = Vector<u32>.withCapacity(body.code.length + 1);
        let defines = Vector<u32>.withCapacity(body.code.length);
        for (const at of 0..body.code.length) {
            starts.push(uses.length as u32);
            defines.push(self.usesOf(body, at, &mut uses));
        }
        starts.push(uses.length as u32);
        // Uses before any definition, and definitions, of each block.
        let entry = BitTable.new(count, locals);
        let killed = BitTable.new(count, locals);
        for (const b of 0..count) {
            for (const i of (self.blocks[b].first..self.blocks[b].end).reverse()) {
                if (defines[i] != NONE) {
                    entry.clear(b, defines[i]);
                    killed.set(b, defines[i]);
                }
                for (const n of starts[i]..starts[i + 1]) { entry.set(b, uses[n]); }
            }
        }
        let changed = true;
        while (changed) {
            changed = false;
            for (const b of (0..count).reverse()) {
                for (const next of self.blocks[b].next) {
                    if (*next != NONE && entry.flow(*next as usize, b, &killed)) { changed = true; }
                }
            }
        }
        self.deaths.clear();
        self.deathStarts.clear();
        let state = BitTable.new(1, locals);
        for (const b of 0..count) {
            self.deathStarts.push(self.deaths.length);
            state.reset();
            for (const next of self.blocks[b].next) { if (*next != NONE) { state.join(&entry, *next as usize); } }
            for (const i of (self.blocks[b].first..self.blocks[b].end).reverse()) {
                if (defines[i] != NONE) { state.clear(0, defines[i]); }
                for (const n of starts[i]..starts[i + 1]) { if (state.set(0, uses[n])) { self.deaths.push((i, uses[n])); } }
            }
        }
        self.deathStarts.push(self.deaths.length);
        return entry;
    }

    // Functions

    // Check functions that call each other.
    private function checkGroup(self: &mut Checker, group: &Vector<u32>): void {
        // Summaries only grow, so this ends when loans stop flowing further.
        let pending = group.length > 1 || self.compiler.calls(group[0], group[0]);
        while (pending) {
            pending = false;
            for (const id of group) { if (self.checkInstance(*id, false)) { pending = true; } }
        }
        for (const id of group) { self.checkInstance(*id, true); }
    }

    private function checkInstance(self: &mut Checker, id: u32, report: bool): bool {
        return match (&self.compiler.instances[id].body) {
            Some(body) => self.check(id as usize, body, report),
            None => false,
        };
    }

    // Check one function. Returns whether its summary changed.
    private function check(self: &mut Checker, id: usize, body: &Body, report: bool): bool {
        self.report = report;
        self.instance = id as u32;
        self.split(body);
        self.buildPaths(body);
        self.buildOperands(body);
        if (report) { self.checkMoves(body); }
        self.parameters = body.parameters;
        self.findChanges(body);
        self.loans.clear();
        self.loanIds.clear();
        self.escaped.clear();
        const total = body.locals.length + self.captures.length;
        self.result = emptySummary(body.parameters as usize + self.captures.length * 2);
        self.result.parameters = body.parameters as usize;
        self.tracked.clear();
        self.knotted.clear();
        self.knotted.resize(total, false);
        self.mixed.clear();
        self.mixed.resize((body.parameters * PARTS) as usize, false);
        self.mixes = false;
        self.borrowed.clear();
        self.borrowed.resize(total, NONE);
        self.active.clear();
        self.held.clear();
        for (const _ of 0..total) { self.held.push(Held.empty()); }
        let any = !self.captures.isEmpty();
        for (const local of &body.locals) {
            const holds = self.compiler.shapes.holdsBorrow(local.type);
            if (holds) { any = true; }
            self.tracked.push(holds);
        }
        for (const _ of &self.captures) { self.tracked.push(true); }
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
            // Only a reference has something that it refers to itself.
            let outer = Vector<u32>.new();
            if (self.isReference(type)) { outer.push(i * PARTS); }
            const held = self.fit(type, Held { outer, inner: Vector.from([i * PARTS + 1, i * PARTS + 2]) });
            if (!held.isEmpty()) { entry[0].push((i + 1, held)); }
        }
        for (const k of 0..self.captures.length) {
            const symbol = self.symbolOf(k);
            let inner = Vector<u32>.new();
            if (self.isReference(self.captures[k])) {
                inner.append(&[symbol + PARTS, symbol + PARTS + 1, symbol + PARTS + 2]);
            } else if (self.compiler.shapes.holdsBorrow(self.captures[k])) {
                inner.append(&[symbol + 1, symbol + 2]);
            }
            entry[0].push(((body.locals.length + k) as u32, Held { outer: Vector.from([symbol]), inner: inner }));
        }
        self.report = false;
        let changed = true;
        while (changed) {
            changed = false;
            if (self.mixes) {
                // Earlier results left these references out.
                self.mixes = false;
                queued.fill(true);
            }
            for (const b of 0..self.blocks.length) {
                if (!queued[b]) { continue; }
                queued[b] = false;
                self.runBlock(body, b, &entry);
                for (const next of self.blocks[b].next) {
                    if (*next == NONE) { continue; }
                    const target = *next as usize;
                    // Forward edges always need one visit.
                    if (self.join(&mut entry[target], &live, target) || target > b) {
                        queued[target] = true;
                        changed = true;
                    }
                }
            }
            if (self.mixes) { changed = true; }
        }
        if (report) {
            self.report = true;
            for (const b of 0..self.blocks.length) { self.runBlock(body, b, &entry); }
        }
        return self.publish(id);
    }

    private function runBlock(self: &mut Checker, body: &Body, b: usize, entry: &Vector<Vector<(u32, Held)>>): void {
        while (self.active.length > 0) {
            const local = self.active.pop()!;
            self.held[local].outer.clear();
            self.held[local].inner.clear();
        }
        for (const item of &entry[b]) { self.assignLocal(item.0, item.1.clone()); }
        let death = self.deathStarts[b + 1];
        let ending = Vector<u32>.new();
        for (const at of self.blocks[b].first..self.blocks[b].end) {
            ending.clear();
            while (death > self.deathStarts[b] && self.deaths[death - 1].0 == at) {
                death -= 1;
                ending.push(self.deaths[death].1);
            }
            self.step(body, at, &ending);
        }
    }

    // Add the current loans to the entry state of a block.
    private function join(self: &Checker, entry: &mut Vector<(u32, Held)>, live: &BitTable, block: usize): bool {
        let changed = false;
        for (const local of &self.active) {
            if (!live.has(block, *local)) { continue; }
            const held = &self.held[*local as usize];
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
        // Nothing can be stored behind a parameter whose type has no room for
        // a reference.
        for (const i of 0..self.result.flows.length) {
            if (self.result.flows[i].isEmpty() || i >= self.result.parameters * PARTS as usize) { continue; }
            const type = self.compiler.instances[id].parameters[i / PARTS as usize];
            const kind = self.compiler.types.kind(type);
            if (kind != TypeKind.Reference || self.compiler.types.kind(self.compiler.types.argument(type, 0)) == TypeKind.Dyn) { continue; }
            if (!self.compiler.shapes.holdsBorrow(self.compiler.types.argument(type, 0))) { self.result.flows[i].clear(); }
        }
        const known = unsafe { &mut *pointerAdd(self.summaries, id) };
        let changed = merge(&mut known.outer, &self.result.outer);
        if (merge(&mut known.inner, &self.result.inner)) { changed = true; }
        if (merge(&mut known.escapes, &self.result.escapes)) { changed = true; }
        while (known.flows.length < self.result.flows.length) { known.flows.push(Vector.new()); }
        for (const i of 0..self.result.flows.length) {
            if (merge(&mut known.flows[i], &self.result.flows[i])) { changed = true; }
        }
        return changed;
    }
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
//
// A function is checked after those it calls, so that their summaries are
// complete. Functions that call each other repeat until nothing changes.
// Several threads take functions in this order, and wait for the summaries
// that others have not finished.
export function checkOwnership(compiler: &mut Compiler): void {
    if (compiler.instances.isEmpty()) { return; }
    compiler.describeShapes();
    findGuards(compiler);
    const before = compiler.sources.diagnostics.length;
    const groups = callGroups(compiler);
    const order = longestFirst(compiler, &groups);
    let escapes = Vector<Escape>.new();
    let (summaries, found) = checkAll(compiler, &groups, &order, &escapes);
    while (true) {
        // Most programs have no function values with such parameters.
        const more = escapesOf(compiler, &summaries);
        if (more.length == escapes.length && more.iterate().zip(escapes.iterate()).every((pair) => pair.0.symbols == pair.1.symbols)) { break; }
        escapes = more;
        (summaries, found) = checkAll(compiler, &groups, &order, &escapes);
    }
    found.sortBy((a, b) => a.position.compare(&b.position));
    for (const item of found.intoIterator()) {
        const errors = compiler.sources.errors;
        compiler.sources.error(item.start, item.end, item.message);
        if (compiler.sources.errors == errors) { continue; }
        for (const (node, message) of item.notes.intoIterator()) {
            const at = compiler.ast.get(node);
            compiler.sources.report(Severity.Note, at.start, at.end, message);
        }
        compiler.explainUse(item.instance);
    }
    checkVisitors(compiler, &summaries);
    compiler.sources.sortFrom(before);
}

function checkAll(compiler: &mut Compiler, groups: &Vector<Vector<u32>>, order: &Vector<usize>, escapes: &Vector<Escape>): (Vector<Summary>, Vector<Found>) {
    let summaries = Vector<Summary>.new();
    let finished = Vector<Atomic<bool>>.new();
    let work: usize = 0;
    for (const instance of &compiler.instances) {
        summaries.push(emptySummary(instance.parameters.length));
        finished.push(Atomic.new(false));
        work += match (&instance.body) { Some(body) => body.code.length, None => 0 };
    }
    const next = Atomic.new<usize>(0);
    const logs = Mutex.new(Vector<Found>.new());
    const lent = Lent.new<Compiler>(compiler);
    const address = &mut summaries[0] as *mut Summary as usize;
    parallelFor(threadsFor(work, 20000), (_) => {
        const shared = lent.get();
        let checker = Checker.new(shared, address as *mut Summary, escapes);
        while (true) {
            const turn = next.add(1);
            if (turn >= order.length) { break; }
            const position = order[turn];
            const group = &groups[position];
            for (const id of group) { waitForCalls(shared, group, *id, &finished); }
            checker.position = position;
            checker.checkGroup(group);
            for (const id of group) { finished[*id].store(true); }
        }
        logs.with((all) => { for (const found of replace(&mut checker.log, Vector.new()).intoIterator()) { all.push(found); } });
    });
    return (summaries, replace(logs.lock().getMut(), Vector.new()));
}

// The parameters that functions used as values let escape, by their types.
function escapesOf(compiler: &Compiler, summaries: &Vector<Summary>): Vector<Escape> {
    let out = Vector<Escape>.new();
    for (const instance of &compiler.instances) {
        const body = &instance.body;
        if (body == null) { continue; }
        for (const i of &body!.code) {
            if (i.op != Op.MakeClosure) { continue; }
            const { parameters, escapes } = &summaries[i.a];
            const symbols = escapes.filter((symbol) => symbol as usize < *parameters * PARTS as usize);
            if (symbols.isEmpty()) { continue; }
            const signature = compiler.types.argumentList(body!.place(i.dest).type);
            const known = out.findIndex((escape) => escape.signature == signature);
            if (known == null) { out.push(Escape { signature, symbols }); } else { merge(&mut out[known!].symbols, &symbols); }
        }
    }
    return out;
}

// Remember the types whose contents unsafe code borrows mutably through a
// shared reference, as the guard of a `Mutex` does.
function findGuards(compiler: &mut Compiler): void {
    let opened = Vector<u32>.new();
    for (const instance of &compiler.instances) {
        const body = &instance.body;
        if (body == null) { continue; }
        for (const i of &body!.code) {
            if (i.op != Op.Borrow || i.kind != 1) { continue; }
            const place = body!.place(i.a);
            if (place.isGlobal || place.local as usize >= body!.locals.length) { continue; }
            let type = body!.locals[place.local as usize].type;
            let target = NONE;
            for (const n of 0..place.count) {
                const step = body!.step(place, n);
                const kind = compiler.types.kind(type);
                if (kind == TypeKind.Pointer) {
                    if (target != NONE) { merge(&mut opened, [target]); }
                    break;
                }
                const isReference = step.kind == Projection.Dereference && kind == TypeKind.Reference;
                if (isReference) { target = compiler.types.isMutable(type) ? NONE : compiler.types.argument(type, 0); }
                type = step.type;
            }
        }
    }
    compiler.openShapes(&opened);
}

// The parameters of each function that `requireApart` marks, also when they
// are only passed on to such a parameter.
function visitorsOf(compiler: &Compiler): Vector<Vector<u32>> {
    let marked = Vector<Vector<u32>>.new();
    let users = Vector<Vector<u32>>.new();
    let pending = Vector<u32>.new();
    for (const _ of &compiler.instances) {
        marked.push(Vector.new());
        users.push(Vector.new());
    }
    for (const id of 0..compiler.instances.length) {
        const body = &compiler.instances[id].body;
        if (body == null) { continue; }
        for (const i of &body!.code) {
            if (i.op == Op.Call) { merge(&mut users[i.a], &[id as u32]); }
            if (i.op != Op.Intrinsic || compiler.text(i.a) != "requireApart") { continue; }
            const from = parameterOf(&body!, body!.item(i.b, 0));
            if (from == null) { continue; }
            merge(&mut marked[id], &[from!]);
            pending.push(id as u32);
        }
    }
    while (pending.length > 0) {
        const callee = pending.pop()!;
        for (const id of users[callee].clone().intoIterator()) {
            const body = &compiler.instances[id].body!;
            for (const i of &body.code) {
                if (i.op != Op.Call || i.a != callee) { continue; }
                for (const parameter of marked[callee].clone().intoIterator()) {
                    const from = parameterOf(body, body.item(i.b, parameter));
                    if (from != null && merge(&mut marked[id], &[from!])) { pending.push(id); }
                }
            }
        }
    }
    return marked;
}

// The local that an operand reads as a whole.
function localOf(body: &Body, id: u32): u32 | null {
    const operand = body.operand(id);
    if (operand.kind != OperandKind.Copy && operand.kind != OperandKind.Move) { return null; }
    const place = body.place(operand.value as u32);
    return place.isGlobal || place.count > 0 ? null : Some(place.local);
}

// The parameter that an operand passes on.
function parameterOf(body: &Body, id: u32): u32 | null {
    let local = localOf(body, id);
    // A parameter can move through a few temporary values.
    for (const _ of 0..8) {
        if (local == null) { return null; }
        if (local! >= 1 && local! <= body.parameters) { return local! - 1; }
        const source = body.code.iterate().find((i) => (i.op == Op.Assign || i.op == Op.Cast) && isWhole(body, i.dest, local!));
        if (source == null) { return null; }
        local = localOf(body, source!.a);
    }
    return null;
}

function isWhole(body: &Body, id: u32, local: u32): bool {
    if (id == 0) { return false; }
    const place = body.place(id);
    return !place.isGlobal && place.count == 0 && place.local == local;
}

// Functions that containers such as `Mutex` call with a reference to their
// value must not return it, because the value can change after the call.
function checkVisitors(compiler: &mut Compiler, summaries: &Vector<Summary>): void {
    const marked = visitorsOf(compiler);
    let wrong = Vector<(u32, u32)>.new();
    for (const id of 0..compiler.instances.length) {
        const body = &compiler.instances[id].body;
        if (body == null) { continue; }
        for (const i of &body!.code) {
            if (i.op != Op.Call) { continue; }
            for (const parameter of &marked[i.a]) {
                const operand = body!.item(i.b, *parameter);
                if (parameterOf(&body!, operand) != null) { continue; }
                const type = body!.operand(operand).type;
                const result = compiler.types.argument(type, compiler.types.get(type).count - 1);
                if (!compiler.shapes.holdsBorrow(result)) { continue; }
                const local = localOf(&body!, operand);
                if (local == null || keeps(&body!, summaries, local!, 0)) { wrong.push((id as u32, i.node)); }
            }
        }
    }
    for (const (instance, node) of wrong.intoIterator()) {
        const at = compiler.ast.get(node);
        const errors = compiler.sources.errors;
        compiler.sources.error(at.start, at.end, String.from("the result refers to a value that can change after this call, return a copy of it"));
        if (compiler.sources.errors > errors) { compiler.explainUse(instance); }
    }
}

// Whether a function in a local can return references to its arguments. What
// is not known counts as a yes.
function keeps(body: &Body, summaries: &Vector<Summary>, local: u32, depth: u32): bool {
    if (depth > 8) { return true; }
    let isKnown = false;
    for (const i of &body.code) {
        if (!isWhole(body, i.dest, local) || i.op == Op.Live || i.op == Op.Empty || i.op == Op.Drop || i.op == Op.DropValue) { continue; }
        isKnown = true;
        match (i.op) {
            MakeClosure => {
                const summary = &summaries[i.a];
                const isArgument = (symbol: &u32): bool => *symbol % PARTS == 0 && *symbol as usize < summary.parameters * PARTS as usize;
                if (summary.outer.asSlice().some(isArgument) || summary.inner.asSlice().some(isArgument)) { return true; }
            },
            Assign => {
                const source = localOf(body, i.a);
                if (source == null || keeps(body, summaries, source!, depth + 1)) { return true; }
            },
            _ => { return true; },
        }
    }
    return !isKnown;
}

// The order in which threads take groups. A group with many callers above it
// holds up the most work, so it comes early. That also puts every group behind
// those that it calls.
function longestFirst(compiler: &Compiler, groups: &Vector<Vector<u32>>): Vector<usize> {
    let home = Vector.filled(0 as usize, compiler.instances.length);
    for (const n of 0..groups.length) { for (const id of &groups[n]) { home[*id] = n; } }
    // The work from a group up to the end of the program. Callers are behind
    // the groups that they call.
    let above = Vector.filled(0 as usize, groups.length);
    for (let n = groups.length; n > 0; n -= 1) {
        const own = n - 1;
        for (const id of &groups[own]) { above[own] += 1 + match (&compiler.instances[*id].body) { Some(body) => body.code.length, None => 0 }; }
        for (const id of &groups[own]) {
            const body = &compiler.instances[*id].body;
            if (body == null) { continue; }
            for (const i of &body!.code) {
                for (const k of 0..compiler.calleeCount(*i)) {
                    const callee = home[compiler.calleeOf(&body!, *i, k) ?? continue];
                    if (callee != own) { above[callee] = above[callee].max(above[own]); }
                }
            }
        }
    }
    let order = (0..groups.length).collect();
    order.asMutSlice().sortBy((a, b) => above[*b].compare(&above[*a]));
    return order;
}

function waitForCalls(compiler: &Compiler, group: &Vector<u32>, id: u32, finished: &Vector<Atomic<bool>>): void {
    const body = &compiler.instances[id].body;
    if (body == null) { return; }
    for (const i of &body!.code) {
        for (const n of 0..compiler.calleeCount(*i)) {
            const callee = compiler.calleeOf(&body!, *i, n) ?? continue;
            if (group.contains(&callee)) { continue; }
            while (!finished[callee].load()) { yieldNow(); }
        }
    }
}

extend Compiler {
    // The functions whose summaries matter for an instruction. There is one
    // for each method table when a method is only known while the program runs.
    private function calleeCount(self: &Compiler, i: Instruction): usize {
        return match (i.op) {
            Call | MakeClosure => 1,
            CallMethod => self.tables.length,
            _ => 0,
        };
    }

    private function calleeOf(self: &Compiler, body: &Body, i: Instruction, n: usize): u32 | null {
        if (i.op != Op.CallMethod) { return Some(i.a); }
        return self.methodOf(n, self.types.argument(body.operand(i.a).type, 0), i.c);
    }

    // The method in a slot of a table, if the table belongs to an interface.
    private function methodOf(self: &Compiler, table: usize, contract: u32, slot: u32): u32 | null {
        const { contract: own, methods } = &self.tables[table];
        return *own != contract || methods[slot] == NO_METHOD ? null : Some(methods[slot]);
    }

    private function calls(self: &Compiler, from: u32, to: u32): bool {
        const body = &self.instances[from].body;
        if (body == null) { return false; }
        for (const i of &body!.code) {
            for (const n of 0..self.calleeCount(*i)) { if (self.calleeOf(&body!, *i, n) == Some(to)) { return true; } }
        }
        return false;
    }
}

// Position of the search in one function.
struct Visit {
    id: u32;
    next: usize;
    // Functions of the next instruction that were already visited.
    callee: usize;
}

// Functions that call each other in groups, each one after the groups it
// calls, and groups that do not depend on each other next to each other. This is Tarjan's algorithm with a stack of its own, because chains
// of calls can be long.
function callGroups(compiler: &Compiler): Vector<Vector<u32>> {
    const count = compiler.instances.length;
    let groups = Vector<Vector<u32>>.new();
    let order = Vector<u32>.new();
    order.resize(count, NONE);
    let lowest = order.clone();
    let isOpen = Vector<bool>.new();
    isOpen.resize(count, false);
    let open = Vector<u32>.new();
    let path = Vector<Visit>.new();
    let reached: u32 = 0;
    for (const root of 0..count) {
        if (order[root] != NONE) { continue; }
        path.push(Visit { id: root as u32, next: 0, callee: 0 });
        while (path.length > 0) {
            const last = path.length - 1;
            const id = path[last].id;
            if (order[id] == NONE) {
                order[id] = reached;
                lowest[id] = reached;
                reached += 1;
                open.push(id);
                isOpen[id] = true;
            }
            let callee = NONE;
            match (&compiler.instances[id].body) {
                Some(body) => {
                    let (at, n) = (path[last].next, path[last].callee);
                    while (at < body.code.length && callee == NONE) {
                        const i = body.code[at];
                        if (n >= compiler.calleeCount(i)) {
                            (at, n) = (at + 1, 0);
                            continue;
                        }
                        n += 1;
                        const next = compiler.calleeOf(body, i, n - 1) ?? continue;
                        if (order[next] == NONE) { callee = next; } else if (isOpen[next]) { lowest[id] = lowest[id].min(order[next]); }
                    }
                    path[last].next = at;
                    path[last].callee = n;
                },
                None => {},
            }
            if (callee != NONE) {
                path.push(Visit { id: callee, next: 0, callee: 0 });
                continue;
            }
            path.pop();
            if (path.length > 0) {
                const caller = path[path.length - 1].id;
                lowest[caller] = lowest[caller].min(lowest[id]);
            }
            if (lowest[id] != order[id]) { continue; }
            let group = Vector<u32>.new();
            while (true) {
                const member = open.pop()!;
                isOpen[member] = false;
                group.push(member);
                if (member == id) { break; }
            }
            groups.push(group);
        }
    }
    return byDepth(compiler, groups);
}

// Sort groups by the length of the longest chain of calls below them.
function byDepth(compiler: &Compiler, groups: Vector<Vector<u32>>): Vector<Vector<u32>> {
    let depths = Vector<u32>.new();
    depths.resize(compiler.instances.length, 0);
    let levels = Vector<Vector<Vector<u32>>>.new();
    for (const group of groups.intoIterator()) {
        let depth: u32 = 0;
        for (const id of &group) {
            match (&compiler.instances[*id].body) {
                Some(body) => {
                    for (const i of &body.code) {
                        for (const n of 0..compiler.calleeCount(*i)) { depth = depth.max(compiler.calleeOf(body, *i, n).map((id) => depths[id]) ?? 0); }
                    }
                },
                None => {},
            }
        }
        for (const id of &group) { depths[*id] = depth + 1; }
        while (levels.length <= depth as usize) { levels.push(Vector.new()); }
        levels[depth].push(group);
    }
    let out = Vector<Vector<u32>>.new();
    for (const level of levels.intoIterator()) { for (const group of level.intoIterator()) { out.push(group); } }
    return out;
}

// A number for the element that a constant index selects, or zero.
function knownIndex(body: &Body, step: Step): u32 {
    const operand = body.operand(step.index);
    return operand.kind == OperandKind.Integer && operand.value < 1000000 ? operand.value as u32 + 1 : 0;
}
