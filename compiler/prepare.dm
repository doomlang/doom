// Gets a graph ready for registers.
//
// Instructions of a processor can do more than one thing: compare and jump,
// add a shifted number, or access memory at a sum. This file finds the values
// that become a part of another instruction, puts constants where somebody
// needs them, and decides the order of the blocks.
import { divideStart } from "./early.dm";
import { lift } from "./flow.dm";
import { conditionFrom, Do, End, Graph, hasFirst, isCall, isFixed, Loops, NOWHERE, Paths, Type, Value } from "./graph.dm";
import { Machine, Operation, Shift } from "./machine.dm";
import { replace } from "std/memory";

export struct Plan {
    // The blocks in the order of their code.
    order: Vector<u32>;
    // Values without a register, because those that use them compute them.
    isFolded: Vector<bool>;
    // In how many loops each block is.
    depths: Vector<u32>;
    // The block that builds the frame, or 0 if the function starts with that.
    entrance: u32;
    // The blocks before it.
    isEarly: Vector<bool>;
}

struct Preparer {
    graph: &mut Graph;
    asm: &dyn Machine;
    isFolded: Vector<bool>;
    // Constants in registers, by the constant and its block.
    placed: Map<u64, u32>;
}

export function prepare(graph: &mut Graph, asm: &dyn Machine): Plan {
    divideWays(graph);
    lift(graph);
    const start = divideStart(graph);
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    let work = Preparer { graph: graph, asm: asm, isFolded: Vector.new(), placed: Map.new() };
    work.sinkTests(&paths);
    work.isFolded = Vector.filled(false, work.graph.values.length);
    work.foldTests(&paths);
    work.foldAddresses(&paths, &loops);
    work.foldShifts(&paths);
    work.dropExtensions(&paths);
    work.placeConstants(&paths, &loops);
    let depths = Vector.filled(0 as u32, work.graph.blocks.length);
    for (const n of 0..work.graph.blocks.length as u32) { depths[n] = loops.depth(n); }
    const isRare = findRare(work.graph, &paths);
    const order = arrange(work.graph, &paths, &loops, &isRare);
    return Plan { order: order, isFolded: work.isFolded, depths: depths, entrance: start.entrance, isEarly: start.isEarly };
}

// A block that chooses needs blocks before it that lead nowhere else, because
// they move the values to their place. Those before the end of the function can
// become ends themselves, see `divideStart`.
function divideWays(graph: &mut Graph): void {
    for (const id of 0..graph.blocks.length as u32) {
        if (graph.blocks[id].end != End.Branch) { continue; }
        for (const isYes of [true, false]) {
            const next = *isYes ? graph.blocks[id].yes : graph.blocks[id].no;
            if (graph.blocks[next].from.length < 2) { continue; }
            const isEnd = graph.blocks[next].end == End.Return && graph.blocks[next].code.isEmpty();
            if (!isEnd && !graph.blocks[next].code.iterate().some((own) => graph.values[*own].op == Do.Phi)) { continue; }
            const at = graph.blocks[next].from.iterate().findIndex((from) => *from == id) ?? continue;
            const between = graph.addBlock();
            graph.jump(between, next);
            graph.blocks[between].from.push(id);
            graph.blocks[next].from[at] = between;
            if (*isYes) { graph.blocks[id].yes = between; } else { graph.blocks[id].no = between; }
        }
    }
}

function isTest(op: Do): bool { return op == Do.Compare || op == Do.CompareFloats; }

export function operationFor(op: Do): Operation | null {
    return match (op) {
        Add | AddChecked => Some(Operation.Add),
        Subtract | SubtractChecked => Some(Operation.Subtract),
        Multiply | MultiplyChecked => Some(Operation.Multiply),
        And => Some(Operation.And),
        Or => Some(Operation.Or),
        Xor => Some(Operation.Xor),
        ShiftLeft => Some(Operation.ShiftLeft),
        ShiftRight => Some(Operation.ShiftRight),
        ShiftRightUnsigned => Some(Operation.ShiftRightUnsigned),
        _ => null,
    };
}

// How an instruction can shift its right side.
export function shiftOf(op: Do): Shift | null {
    return match (op) {
        ShiftLeft => Some(Shift.Left),
        ShiftRightUnsigned => Some(Shift.RightUnsigned),
        ShiftRight => Some(Shift.Right),
        RotateRight => Some(Shift.Rotate),
        _ => null,
    };
}

extend Preparer {
    // Tests

    // Compare right before the result is used, which then takes no register.
    private function sinkTests(self: &mut Preparer, paths: &Paths): void {
        const uses = self.graph.uses();
        for (const block of &paths.order) {
            let code = Vector<u32>.new();
            for (const id of replace(&mut self.graph.blocks[*block].code, Vector.new()).intoIterator()) {
                const value = self.graph.values[id];
                if ((value.op == Do.TrapIf || value.op == Do.Choose || value.op == Do.Increment) && self.shouldSink(value.a, *block, &uses)) {
                    const own = self.copyTest(value.a, *block);
                    code.push(own);
                    self.graph.values[id].a = own;
                }
                code.push(id);
            }
            const test = self.graph.blocks[*block].test;
            if (self.graph.blocks[*block].end == End.Branch && self.shouldSink(test, *block, &uses)) {
                const own = self.copyTest(test, *block);
                code.push(own);
                self.graph.blocks[*block].test = own;
            }
            self.graph.blocks[*block].code = code;
        }
        const after = self.graph.uses();
        for (const block of &paths.order) {
            const values = &self.graph.values;
            self.graph.blocks[*block].code.retain((id) => !isTest(values[*id].op) || after[*id] > 0);
        }
    }

    private function shouldSink(self: &Preparer, id: u32, block: u32, uses: &Vector<u32>): bool {
        const value = self.graph.values[id];
        return isTest(value.op) && (value.block != block || uses[id] > 1);
    }

    private function copyTest(self: &mut Preparer, id: u32, block: u32): u32 {
        const value = self.graph.values[id];
        return self.graph.create(Value { ...value, block: block });
    }

    private function foldTests(self: &mut Preparer, paths: &Paths): void {
        const uses = self.graph.uses();
        for (const block of &paths.order) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if ((value.op == Do.TrapIf || value.op == Do.Choose || value.op == Do.Increment) && isTest(self.graph.values[value.a].op) && uses[value.a] == 1) { self.isFolded[value.a] = true; }
            }
            const test = self.graph.blocks[*block].test;
            if (self.graph.blocks[*block].end == End.Branch && isTest(self.graph.values[test].op) && uses[test] == 1) { self.isFolded[test] = true; }
        }
    }

    // Addresses

    // Let accesses to memory add an index themselves, if that saves every use
    // of the sum.
    private function foldAddresses(self: &mut Preparer, paths: &Paths, loops: &Loops): void {
        const uses = self.graph.uses();
        const count = self.graph.values.length;
        let fitting = Vector.filled(0 as u32, count);
        // The size of the accesses at a sum, and the largest distance from it.
        let sizes = Vector.filled(0 as u8, count);
        let offsets = Vector.filled(0 as u64, count);
        for (const block of &paths.order) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if (value.op != Do.Load && value.op != Do.Store) { continue; }
                const sum = self.graph.values[value.a];
                if (sum.op != Do.Add || sum.type != Type.Long || isFixed(self.graph.values[sum.b].op) || loops.of[sum.block] != loops.of[*block]) { continue; }
                if (!self.asm.takesIndex(value.size as usize, 0, false, value.number)) { continue; }
                sizes[value.a] = fitting[value.a] == 0 || sizes[value.a] == value.size ? value.size : 255;
                offsets[value.a] = offsets[value.a].max(value.number);
                fitting[value.a] += 1;
            }
        }
        let sums = Vector<u32>.new();
        for (const id of 1..count as u32) {
            if (fitting[id] == 0 || fitting[id] != uses[id]) { continue; }
            self.isFolded[id] = true;
            sums.push(id);
            // The index goes to the right.
            const (left, right) = (self.graph.values[id].a, self.graph.values[id].b);
            if (self.isIndex(left) && !self.isIndex(right)) {
                self.graph.values[id].a = right;
                self.graph.values[id].b = left;
            }
        }
        let good = Vector.filled(0 as u32, count);
        for (const id of &sums) {
            const index = self.graph.values[*id].b;
            const shift = self.shiftOf(index);
            if (shift != 0 && self.asm.takesIndex(sizes[*id] as usize, shift, false, offsets[*id])) { good[index] += 1; }
        }
        let shifts = Vector<u32>.new();
        let isBad = Vector.filled(false, count);
        for (const id of &sums) {
            let index = self.graph.values[*id].b;
            const shift = self.shiftOf(index);
            if (shift != 0 && good[index] == uses[index]) {
                if (!self.isFolded[index]) { self.isFolded[index] = true; shifts.push(index); }
                if (!self.asm.takesIndex(sizes[*id] as usize, shift, true, offsets[*id])) { isBad[index] = true; }
            } else if (self.isShort(index) && self.asm.takesIndex(sizes[*id] as usize, 0, true, offsets[*id])) {
                good[index] += 1;
            }
        }
        for (const id of &shifts) { const index = self.graph.values[*id].a; if (!isBad[*id] && self.isShort(index)) { good[index] += 1; } }
        for (const id of 1..count as u32) { if (good[id] > 0 && good[id] == uses[id] && self.isShort(id)) { self.isFolded[id] = true; } }
    }

    private function shiftOf(self: &Preparer, id: u32): u32 {
        const value = self.graph.values[id];
        return value.op == Do.ShiftLeft && self.graph.values[value.b].op == Do.Constant ? self.graph.values[value.b].number as u32 : 0;
    }

    private function isShort(self: &Preparer, id: u32): bool {
        const value = self.graph.values[id];
        return value.op == Do.Extend && value.type == Type.Long && value.size == 4;
    }

    private function isIndex(self: &Preparer, id: u32): bool { return self.shiftOf(id) != 0 || self.isShort(id); }

    private function canShift(self: &Preparer, operation: Operation, part: Value): bool {
        const how = shiftOf(part.op) ?? return false;
        if (how == Shift.Rotate) { return self.asm.takesShift(operation, how, part.number as u32); }
        const count = self.graph.values[part.b];
        return count.op == Do.Constant && self.asm.takesShift(operation, how, count.number as u32);
    }

    // Shifts and products that a sum can take.
    private function foldShifts(self: &mut Preparer, paths: &Paths): void {
        const uses = self.graph.uses();
        for (const block of &paths.order) {
            for (const n of 0..self.graph.blocks[*block].code.length) {
                const id = self.graph.blocks[*block].code[n];
                const value = self.graph.values[id];
                if (self.isFolded[id]) { continue; }
                const operation = match (value.op) { Add | Subtract | And | Or | Xor => operationFor(value.op) ?? continue, _ => { continue; } };
                const canSwap = value.op != Do.Subtract;
                for (const isRight of [true, false]) {
                    if (!*isRight && !canSwap) { break; }
                    const own = *isRight ? value.b : value.a;
                    const other = *isRight ? value.a : value.b;
                    const part = self.graph.values[own];
                    if (uses[own] != 1 || part.block != *block || self.isFolded[own] || part.type != value.type || isFixed(self.graph.values[other].op)) { continue; }
                    const isShifted = self.canShift(operation, part);
                    const isProduct = part.op == Do.Multiply && self.asm.hasMultiplyAdd() && (value.op == Do.Add || value.op == Do.Subtract);
                    if (!isShifted && !isProduct) { continue; }
                    self.graph.values[id].a = other;
                    self.graph.values[id].b = own;
                    self.isFolded[own] = true;
                    break;
                }
            }
        }
    }

    // Instructions with four bytes fill the upper half of their register with
    // zeros, so those numbers are long already.
    private function dropExtensions(self: &mut Preparer, paths: &Paths): void {
        for (const block of &paths.order) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if (value.op != Do.Extend || value.type != Type.Long || value.size != 4 || self.isFolded[*id]) { continue; }
                const from = self.graph.values[value.a];
                const isClean = match (from.op) {
                    Compare | CompareFloats => true,
                    RotateRight | TakeBits => !value.isSigned,
                    Load => !from.isSigned && !value.isSigned,
                    Add | Subtract | And | Or | Xor | ShiftLeft | ShiftRightUnsigned => !value.isSigned,
                    _ => false,
                };
                if (isClean && from.type == Type.Short && !self.isFolded[value.a]) { self.graph.values[*id].op = Do.Narrow; }
            }
        }
    }

    // Constants

    private function zero(self: &Preparer, id: u32): bool {
        const value = self.graph.values[id];
        return value.op == Do.Constant && value.number == 0;
    }

    // Whether an instruction takes a constant without a register.
    private function takes(self: &Preparer, user: Value, operand: u32, constant: u32): bool {
        const value = self.graph.values[constant];
        const isLong = user.type == Type.Long;
        match (user.op) {
            Add | Subtract | And | Or | Xor | AddChecked | SubtractChecked | Multiply | MultiplyChecked => {
                if (operand == 0) { return (user.op == Do.Subtract || user.op == Do.SubtractChecked) && self.zero(constant) && !isFixed(self.graph.values[user.b].op); }
                if (value.op != Do.Constant || isFixed(self.graph.values[user.a].op)) { return false; }
                if (user.op == Do.MultiplyChecked) { return false; }
                return self.asm.takesConstant(operationFor(user.op) ?? Operation.Add, value.number, isLong);
            },
            ShiftLeft | ShiftRight | ShiftRightUnsigned => { return operand == 1; },
            Compare => { return operand == 1 && value.op == Do.Constant && !isFixed(self.graph.values[user.a].op) && self.asm.takesConstant(Operation.Subtract, value.number, user.size == 8); },
            TrapIndex => {
                const other = operand == 0 ? user.b : user.a;
                return value.op == Do.Constant && !isFixed(self.graph.values[other].op) && self.asm.takesConstant(Operation.Subtract, value.number, true);
            },
            Load => { return operand == 0 && value.op == Do.Slot; },
            Store => { return operand == 0 ? value.op == Do.Slot : value.number == 0 && (value.op == Do.Constant || value.op == Do.Float); },
            Copy | Clear => { return value.op == Do.Slot; },
            Choose => { return operand > 0 && self.zero(constant); },
            _ => { return false; },
        }
    }

    // Give instructions their own copies of constants that they need in a
    // register. Loops get them before they start.
    private function placeConstants(self: &mut Preparer, paths: &Paths, loops: &Loops): void {
        for (const id of &self.graph.blocks[0].code) { if (isFixed(self.graph.values[*id].op)) { self.isFolded[*id] = true; } }
        // What other blocks need at their end.
        let waiting = Vector<Vector<u32>>.new();
        for (const _ of 0..self.graph.blocks.length) { waiting.push(Vector.new()); }
        for (const block of &paths.order) {
            let code = Vector<u32>.new();
            const old = replace(&mut self.graph.blocks[*block].code, Vector.new());
            for (const id of &old) {
                const value = self.graph.values[*id];
                // Those of folded values belong to the instruction that has them.
                if (value.op != Do.Phi && !isCall(value.op) && !isFixed(value.op)) {
                    if (hasFirst(value.op) && value.a != 0) { self.graph.values[*id].a = self.placeFor(*id, 0, value.a, *block, paths, loops, &mut code, &mut waiting); }
                    if (value.b != 0) { self.graph.values[*id].b = self.placeFor(*id, 1, value.b, *block, paths, loops, &mut code, &mut waiting); }
                    if (value.c != 0 && (value.op == Do.Choose || value.op == Do.Atomic)) { self.graph.values[*id].c = self.placeFor(*id, 2, value.c, *block, paths, loops, &mut code, &mut waiting); }
                }
                code.push(*id);
            }
            self.graph.blocks[*block].code = code;
        }
        for (const n of 0..waiting.length) { self.graph.blocks[n].code.append(&waiting[n]); }
    }

    private function placeFor(
        self: &mut Preparer, user: u32, operand: u32, id: u32, block: u32, paths: &Paths, loops: &Loops, code: &mut Vector<u32>, waiting: &mut Vector<Vector<u32>>,
    ): u32 {
        const value = self.graph.values[id];
        if (!isFixed(value.op) || self.takes(self.graph.values[user], operand, id)) { return id; }
        let target = block;
        let loop = loops.of[block];
        if (loop != NOWHERE) {
            while (loops.list[loop].parent != NOWHERE) { loop = loops.list[loop].parent; }
            target = paths.dominator[loops.list[loop].header];
        }
        const key = id as u64 << 32 | target as u64;
        const known = self.placed.get(&key);
        if (known != null) { return *known!; }
        const own = self.graph.create(Value { ...value, block: target });
        self.isFolded.push(false);
        self.placed.set(key, own);
        if (target == block) { code.push(own); } else { waiting[target].push(own); }
        return own;
    }
}

// Put the blocks in an order that keeps loops together, and those that hardly
// ever run or end in a failure behind the others.
function arrange(graph: &Graph, paths: &Paths, loops: &Loops, isRare: &Vector<bool>): Vector<u32> {
    let isCold = Vector.filled(false, graph.blocks.length);
    for (let n = paths.order.length; n > 1; n -= 1) {
        const id = paths.order[n - 1];
        const block = &graph.blocks[id];
        isCold[id] = match (block.end) {
            Stop => true,
            Jump => isCold[block.yes] && graph.blocks[block.yes].from.length == 1,
            Branch => isCold[block.yes] && isCold[block.no],
            _ => false,
        };
    }
    let out = Vector<u32>.new();
    let isDone = Vector.filled(false, graph.blocks.length);
    let (hot, rare, cold) = (Vector<u32>.new(), Vector<u32>.new(), Vector<u32>.new());
    for (const id of &paths.order) { if (isCold[*id]) { cold.push(*id); } else if (isRare[*id]) { rare.push(*id); } else { hot.push(*id); } }
    addRegion(&hot, NOWHERE, graph, loops, &mut isDone, &mut out);
    addRegion(&rare, NOWHERE, graph, loops, &mut isDone, &mut out);
    out.append(&cold);
    return out;
}

// Blocks that run much less often than those around them, as far as the
// conditions tell. Numbers are rarely negative, and text is rarely more than
// ASCII.
function findRare(graph: &Graph, paths: &Paths): Vector<bool> {
    let out = Vector.filled(false, graph.blocks.length);
    for (const n of 1..paths.order.length) {
        const id = paths.order[n];
        let isRare = true;
        for (const before of &graph.blocks[id].from) {
            // Ways back from the end of a loop say nothing.
            if (!paths.isReached(*before) || paths.index[*before] as usize >= n) { continue; }
            if (out[*before]) { continue; }
            const block = &graph.blocks[*before];
            const isUnlikely = block.end == End.Branch && block.yes != block.no && match (expected(graph, block.test)) { Some(isYes) => (isYes ? block.no : block.yes) == id, None => false };
            if (!isUnlikely) { isRare = false; break; }
        }
        out[id] = isRare;
    }
    return out;
}

// What a condition nearly always is, or null if nobody can tell.
function expected(graph: &Graph, test: u32): bool | null {
    const value = graph.values[test];
    if (value.op != Do.Compare || graph.values[value.b].op != Do.Constant) { return null; }
    const number = graph.values[value.b].number;
    return match (conditionFrom(value.kind)) {
        Less => number == 0 ? false : null,
        GreaterEqual => number == 0 ? true : null,
        AboveEqual => number == 0x80 ? false : null,
        Below => number == 0x80 ? true : null,
        Above => number == 0x7F ? false : null,
        BelowEqual => number == 0x7F ? true : null,
        _ => null,
    };
}

function addRegion(blocks: &Vector<u32>, own: u32, graph: &Graph, loops: &Loops, isDone: &mut Vector<bool>, out: &mut Vector<u32>): void {
    for (const id of blocks) {
        if (isDone[*id]) { continue; }
        if (loops.of[*id] == own) {
            isDone[*id] = true;
            out.push(*id);
            continue;
        }
        // The loop that starts here
        let inner = loops.of[*id];
        while (loops.list[inner].parent != own) { inner = loops.list[inner].parent; }
        const members = blocks.iterate().filter((block) => loops.contains(inner, **block)).map((block) => *block).collect();
        const start = out.length;
        addRegion(&members, inner, graph, loops, isDone, out);
        // A block that only leads back to the start comes before it, so that
        // no round needs a second jump.
        const last = lastWay(graph, out, start) ?? continue;
        const moved = out.removeAt(last);
        out.insert(start, moved);
    }
}

// The last block of a loop that leads back from a branch to the start.
function lastWay(graph: &Graph, order: &Vector<u32>, start: usize): usize | null {
    const header = order[start];
    for (let n = order.length; n > start + 1; n -= 1) {
        const block = &graph.blocks[order[n - 1]];
        if (block.end == End.Jump && block.yes == header && block.from.length == 1 && graph.blocks[block.from[0]].end == End.Branch) { return n - 1; }
    }
    return null;
}
