// Writes the instructions of a graph whose values have registers.
import { Do, End, FLOATS, Graph, isCall, isFixed, NOTHING, ON_STACK, stackOffset, stackSize, conditionFrom, Type, Value } from "./graph.dm";
import {
    Address, at, Atomic, BitCount, Condition, FloatChange, FloatOperation, FRAME, Indexed, inStack, LaneWork, Machine, opposite, Roles, Second, STACK, ZERO, Shift,
} from "./machine.dm";
import { aligned, Helper, Link, LinkKind, PROBE, Routine, Writer } from "./native.dm";
import { operationFor, Plan, prepare, shiftOf } from "./prepare.dm";
import { assignRegisters, Homes, isFloat, WRITE } from "./registers.dm";
import { Symbol, symbolKey } from "./units.dm";

// The register that the instructions of this file may use for a moment.
const SCRATCH: u32 = 16;

// Where a value is, or has to go.
enum PlaceKind { Nothing, Register, Memory }

struct Place {
    kind: PlaceKind;
    register: u32;
    address: Address;
    size: usize;
}

const NOWHERE: Place = Place { kind: PlaceKind.Nothing, register: 0, address: Address { base: 0, offset: 0 }, size: 0 };

// A value on its way to another place. Without a place it comes from, it is
// one that the processor can compute anywhere.
struct Move {
    to: Place;
    from: Place;
    value: u32;
}

// A failure, which is written behind the rest of its function.
struct Failure {
    label: u32;
    message: u64;
    node: u32;
    isIndex: bool;
    index: Second;
    length: Second;
    // The place of the call, if the caller passed it.
    caller: Place;
}

function laneWorkFrom(kind: u8): LaneWork {
    return match (kind) {
        0 => LaneWork.Add, 1 => LaneWork.Subtract, 2 => LaneWork.Multiply, 3 => LaneWork.And, 4 => LaneWork.Or, 5 => LaneWork.Xor, 6 => LaneWork.FloatAdd,
        7 => LaneWork.FloatSubtract, 8 => LaneWork.FloatMultiply, 9 => LaneWork.FloatDivide, 10 => LaneWork.MultiplyWide, 11 => LaneWork.Equal,
        12 => LaneWork.Less, 13 => LaneWork.LessUnsigned, 14 => LaneWork.FloatEqual, 15 => LaneWork.FloatLess, 16 => LaneWork.FloatAtMost,
        17 => LaneWork.Minimum, 18 => LaneWork.Maximum, 19 => LaneWork.MinimumUnsigned, _ => LaneWork.MaximumUnsigned,
    };
}

struct Emitter {
    graph: Graph;
    out: Writer;
    plan: Plan;
    homes: Homes;
    roles: Roles;
    spare: u32;
    callee: u32;
    // Registers that calls change.
    free: u64;
    isWindows: bool;
    labels: Vector<u32>;
    // Where a jump to each block ends up.
    targets: Vector<u32>;
    // The block that follows in the code.
    next: u32;
    number: u32;
    nextLoad: usize;
    failures: Vector<Failure>;
    known: Map<(u64, u32), u32>;
    slots: Vector<usize>;
    words: usize;
    saved: Vector<u32>;
    hasFrame: bool;
    // The start of the function is done, and the frame is there.
    isReady: bool;
    leave: u32;
    takesAll: bool;
    // The comparison that the processor still remembers.
    compared: Value;
}

// A function whose values have registers.
export struct Ready {
    graph: Graph;
    plan: Plan;
    homes: Homes;
}

// Find registers for a function. Returns null if there are not enough.
export function getReady(given: Graph, asm: &dyn Machine): Ready | null {
    let graph = given;
    const plan = prepare(&mut graph, asm);
    const homes = assignRegisters(&graph, &plan, asm);
    return homes.hasFailed ? null : Some(Ready { graph: graph, plan: plan, homes: homes });
}

// Write a function behind others.
export function emit(ready: Ready, key: u64, out: Writer, isWindows: bool): Writer {
    const (roles, bank) = (out.asm.get().roles(), out.asm.get().bank());
    let work = Emitter {
        graph: ready.graph, out: out, plan: ready.plan, homes: ready.homes, roles: roles, spare: bank.spare, callee: bank.callee, free: bank.lost, isWindows: isWindows,
        labels: Vector.new(), targets: Vector.new(), next: 0, number: 0, nextLoad: 0, failures: Vector.new(), known: Map.new(), slots: Vector.new(), words: 0, saved: Vector.new(),
        hasFrame: false, isReady: false, leave: 0, takesAll: false, compared: NOTHING,
    };
    for (const register of 0..64 as u32) {
        if (((work.homes.used & bank.usable & ~bank.lost) >> register as u64 & 1) == 1) { work.saved.push(register); }
    }
    work.write(key);
    return work.out;
}

extend Emitter {
    private function write(self: &mut Emitter, key: u64): void {
        const size = self.arrange();
        self.out.asm.alignCode();
        self.out.routines.push(Routine { key: key, start: self.out.asm.position() as u32 });
        for (const _ of 0..self.graph.blocks.length) { self.labels.push(self.out.asm.label()); }
        self.leave = self.out.asm.label();
        self.out.asm.joinAccesses(true);
        const startsEarly = self.hasFrame && self.startsEarly(size);
        if (!startsEarly) { self.enter(size); }
        self.receive();
        let isLeft = false;
        for (const n of 0..self.graph.blocks.length as u32) { const target = self.destination(n); self.targets.push(target); }
        // Nobody stops at blocks without code.
        let order = Vector<u32>.new();
        for (const block of &self.plan.order) { if (order.isEmpty() || self.targets[*block] == *block) { order.push(*block); } }
        for (const n of 0..order.length) {
            const block = order[n];
            self.next = n + 1 < order.length ? order[n + 1] : 0;
            self.out.asm.place(self.labels[block]);
            self.compared = NOTHING;
            if (startsEarly) {
                if (block == self.plan.entrance) { self.enter(size); } else { self.isReady = !self.plan.isEarly[block]; }
            }
            for (const k of 0..self.graph.blocks[block].code.length) {
                const id = self.graph.blocks[block].code[k];
                const op = self.graph.values[id].op;
                if (self.homes.numbers[id] == 0xFFFFFFFF || op == Do.Phi || op == Do.Parameter || op == Do.Result) { continue; }
                self.number = self.homes.numbers[id];
                self.load();
                // An access that is volatile stays one of its own.
                const isVolatile = self.graph.values[id].isVolatile;
                if (isVolatile) { self.out.asm.settle(); }
                if (!self.keepsFlags(op)) { self.compared = NOTHING; }
                self.instruction(id);
                if (isVolatile) { self.out.asm.settle(); }
                self.keep(id);
            }
            self.number = self.homes.ends[block];
            self.load();
            if (self.end(block)) { isLeft = true; }
        }
        if (isLeft) {
            self.isReady = true;
            self.out.asm.place(self.leave);
            self.finish();
        }
        self.writeFailures();
        self.out.asm.joinAccesses(false);
        self.out.asm.finish();
    }

    // The frame

    private function enter(self: &mut Emitter, size: usize): void {
        self.isReady = true;
        if (!self.hasFrame) { return; }
        // The last pair of registers can take the whole frame at once.
        const last = self.saved.length.max(2) - 2;
        const isPair = self.saved.length % 2 == 0 && size == self.saved.length * 8 && size > 0;
        self.takesAll = isPair && self.out.asm.canPush(self.saved[last + 1], self.saved[last], size);
        const probed = self.out.asm.enterFrame(self.takesAll ? 0 : size);
        if (probed != null) {
            const probe = self.out.want(Symbol.Entry as u32, PROBE);
            self.out.links.push(Link { at: probed! as u32, kind: LinkKind.Call, key: probe });
        }
        self.saveRegisters(false);
    }

    // Whether the start of the function found registers that need no frame. A
    // large frame changes registers itself.
    private function startsEarly(self: &Emitter, size: usize): bool {
        if (self.plan.entrance == 0 || size >= 4096) { return false; }
        for (const n of 0..self.plan.isEarly.length) {
            if (!self.plan.isEarly[n]) { continue; }
            for (const id of &self.graph.blocks[n].code) {
                if (self.homes.numbers[*id] != 0xFFFFFFFF && !self.homes.staysIn(*id, self.free)) { return false; }
            }
        }
        return true;
    }

    // Find places on the stack. The result is the size of the frame.
    private function arrange(self: &mut Emitter): usize {
        let isUsed = Vector.filled(false, self.graph.slots.length);
        let (outgoing, hasCall, hasStack) = (0 as usize, false, false);
        for (const block of &self.plan.order) {
            for (const id of &self.graph.blocks[*block].code) {
                const value = self.graph.values[*id];
                if (value.op == Do.Slot) { isUsed[value.a] = true; }
                if (value.op == Do.Parameter && (value.number & ON_STACK as u64) != 0) { hasStack = true; }
                if (!isCall(value.op)) { continue; }
                hasCall = true;
                const list = &self.graph.lists[value.list];
                for (let n: usize = 0; n < list.length; n += 2) {
                    if ((list[n] & ON_STACK) != 0) { outgoing = outgoing.max(stackOffset(list[n]) + stackSize(list[n])); }
                }
            }
        }
        // Functions of Windows can always use four words of their caller.
        let end = aligned(self.isWindows && self.roles.isX64 ? outgoing.max(32) : outgoing, 16);
        self.words = end;
        end += self.homes.wordCount * 8;
        for (const n of 0..self.graph.slots.length) {
            if (!isUsed[n]) { self.slots.push(0); continue; }
            const slot = self.graph.slots[n];
            end = aligned(end, slot.align.max(1));
            self.slots.push(end);
            end += slot.size;
        }
        self.hasFrame = hasCall || hasStack || end > (self.isWindows && self.roles.isX64 ? 32 : 0) || !self.saved.isEmpty();
        return aligned(end, 16) + aligned(self.saved.length * self.savedSize(), 16);
    }

    private function savedSize(self: &Emitter): usize { return self.isWindows && self.roles.isX64 ? 16 : 8; }

    private function saveRegisters(self: &mut Emitter, isLoad: bool): void {
        const size = self.savedSize();
        let first: usize = 0;
        const end = self.takesAll ? self.saved.length - 2 : self.saved.length;
        // Nothing may be below the end of the stack.
        if (self.takesAll && !isLoad) { self.out.asm.pushPair(self.saved[end + 1], self.saved[end], self.saved.length * 8, false); }
        while (first + 1 < end) {
            const place = Address { base: FRAME, offset: 0 - ((first + 2) * size) as i64 };
            if (!self.out.asm.movePair(self.saved[first + 1], self.saved[first], place, isLoad)) { break; }
            first += 2;
        }
        for (const i of first..end) {
            const place = Address { base: FRAME, offset: 0 - ((i + 1) * size) as i64 };
            const register = self.saved[i];
            if (register >= FLOATS) {
                if (isLoad) { self.out.asm.loadFloat(register - FLOATS, place, size); } else { self.out.asm.storeFloat(register - FLOATS, place, size); }
            } else if (isLoad) {
                self.out.asm.load(register, place, 8, false);
            } else {
                self.out.asm.store(register, place, 8);
            }
        }
        if (self.takesAll && isLoad) { self.out.asm.pushPair(self.saved[end + 1], self.saved[end], self.saved.length * 8, true); }
    }

    private function finish(self: &mut Emitter): void {
        if (!self.hasFrame || !self.isReady) { self.out.asm.leaveDirectly(); return; }
        self.saveRegisters(true);
        if (self.takesAll) { self.out.asm.leavePlain(); } else { self.out.asm.leave(); }
    }

    // Places

    private function inRegister(register: u32): Place { return Place { ...NOWHERE, kind: PlaceKind.Register, register: register }; }

    private function inMemory(address: Address, size: usize): Place { return Place { ...NOWHERE, kind: PlaceKind.Memory, address: address, size: size }; }

    // The place of a location in the lists of calls.
    private function placeOf(self: &Emitter, location: u32, isOutgoing: bool): Place {
        if ((location & ON_STACK) == 0) { return Emitter.inRegister(location >= FLOATS ? location : self.out.asm.canonical(location)); }
        const address = isOutgoing ? inStack(stackOffset(location)) : Address { base: FRAME, offset: 16 + stackOffset(location) as i64 };
        return Emitter.inMemory(address, stackSize(location));
    }

    private function wordPlace(self: &Emitter, word: u32, id: u32): Place {
        return Emitter.inMemory(inStack(self.words + word as usize * 8), self.graph.values[id].type == Type.Vector ? 16 : 8);
    }

    // Where a value is while the current instruction reads.
    private function placeNow(self: &Emitter, id: u32): Place {
        const register = self.homes.registerAt(id, self.number * 4);
        if (register != null) { return Emitter.inRegister(register!); }
        const word = self.homes.wordOf(id);
        return word == null ? NOWHERE : self.wordPlace(word!, id);
    }

    // Where a value has to go that a move brings.
    private function homeOf(self: &Emitter, id: u32): Place {
        const word = self.homes.wordOf(id);
        if (word != null) { return self.wordPlace(word!, id); }
        const register = self.homes.registerAt(id, self.homes.numbers[id] * 4 + WRITE);
        return register == null ? NOWHERE : Emitter.inRegister(register!);
    }

    private function isPlaced(self: &Emitter, id: u32): bool { return !(self.plan.isFolded[id] && isFixed(self.graph.values[id].op)); }

    private function moveOf(self: &Emitter, to: Place, id: u32): Move {
        return Move { to: to, from: self.isPlaced(id) ? self.placeNow(id) : NOWHERE, value: id };
    }

    private function register(self: &mut Emitter, id: u32): u32 {
        if (!self.isPlaced(id)) { return ZERO; }
        const register = self.homes.registerAt(id, self.number * 4);
        if (register == null) { self.out.refuse("a value without a register"); return SCRATCH; }
        return register! & 31;
    }

    private function target(self: &mut Emitter, id: u32): u32 {
        const register = self.homes.registerAt(id, self.number * 4 + WRITE);
        if (register == null) { self.out.refuse("a result without a register"); return SCRATCH; }
        return register! & 31;
    }

    // Load what is in memory before an instruction uses it.
    private function load(self: &mut Emitter): void {
        while (self.nextLoad < self.homes.loads.length && self.homes.loads[self.nextLoad].0 <= self.number) {
            const (number, group, register) = self.homes.loads[self.nextLoad];
            self.nextLoad += 1;
            if (number != self.number) { continue; }
            const word = self.homes.wordOf(group);
            const from = word == null ? NOWHERE : self.wordPlace(word!, group);
            self.moveOne(Move { to: Emitter.inRegister(register), from: from, value: group });
        }
    }

    // Store a result that also lives in memory.
    private function keep(self: &mut Emitter, id: u32): void {
        if (self.graph.values[id].type == Type.None || isFixed(self.graph.values[id].op)) { return; }
        const word = self.homes.wordOf(id) ?? return;
        const register = self.homes.registerAt(id, self.number * 4 + WRITE) ?? return;
        self.moveOne(Move { to: self.wordPlace(word, id), from: Emitter.inRegister(register), value: id });
    }

    // Moves

    private function isSame(a: Place, b: Place): bool {
        if (a.kind != b.kind) { return false; }
        return match (a.kind) {
            Nothing => false,
            Register => a.register == b.register,
            Memory => a.address.base == b.address.base && a.address.offset == b.address.offset,
        };
    }

    // Compute a value that is the same everywhere.
    private function compute(self: &mut Emitter, to: u32, id: u32): void {
        const value = self.graph.values[id];
        if (to >= FLOATS) { self.out.asm.setFloat(to - FLOATS, value.number, value.type == Type.Single); return; }
        match (value.op) {
            Constant => { self.out.asm.setConstant(to, value.number, value.type == Type.Long); },
            Float => { self.out.asm.setConstant(to, value.number, true); },
            Slot => { self.out.asm.add(to, STACK, self.slots[value.a] as i64 + value.number as i64); },
            Address => { self.out.addressOfKey(to, self.wanted(value.number), value.kind == 1); },
            Text => { self.out.symbolText(to, value.a); },
            _ => { self.out.written(to, value.number as u32); },
        }
    }

    private function wanted(self: &mut Emitter, key: u64): u64 {
        const kind = key >> 32;
        if (kind != Symbol.Function as u64 && kind != Symbol.Destructor as u64 && kind != Symbol.Wrapper as u64 && kind != Symbol.Receiver as u64) { return key; }
        return kind == Symbol.Function as u64 ? key : self.out.want(kind as u32, (key & 0xFFFFFFFF) as u32);
    }

    private function moveOne(self: &mut Emitter, move: Move): void {
        const (to, from) = (move.to, move.from);
        if (from.kind == PlaceKind.Nothing) {
            if (to.kind == PlaceKind.Register) { self.compute(to.register, move.value); return; }
            const value = self.graph.values[move.value];
            const isZero = (value.op == Do.Constant || value.op == Do.Float) && value.number == 0;
            if (to.size == 16) {
                // Only zero is a vector without a register.
                self.out.asm.store(ZERO, to.address, 8);
                self.out.asm.store(ZERO, Address { ...to.address, offset: to.address.offset + 8 }, 8);
                return;
            }
            if (!isZero) { self.compute(SCRATCH, move.value); }
            self.out.asm.store(isZero ? ZERO : SCRATCH, to.address, to.size);
            return;
        }
        if (to.kind == PlaceKind.Memory) {
            let register = from.register;
            if (from.kind == PlaceKind.Memory && from.size == 16) {
                // The vector register for moments may hold another value.
                for (const offset of [0 as i64, 8]) {
                    self.out.asm.load(SCRATCH, Address { ...from.address, offset: from.address.offset + *offset }, 8, false);
                    self.out.asm.store(SCRATCH, Address { ...to.address, offset: to.address.offset + *offset }, 8);
                }
                return;
            }
            if (from.kind == PlaceKind.Memory) { self.out.asm.load(SCRATCH, from.address, from.size, false); register = SCRATCH; }
            if (register >= FLOATS) { self.out.asm.storeFloat(register - FLOATS, to.address, to.size); } else { self.out.asm.store(register, to.address, to.size); }
            return;
        }
        if (from.kind == PlaceKind.Memory) {
            if (to.register >= FLOATS) { self.out.asm.loadFloat(to.register - FLOATS, from.address, from.size); } else { self.out.asm.load(to.register, from.address, from.size, false); }
            return;
        }
        if (to.register >= FLOATS && from.register >= FLOATS) {
            self.out.asm.moveFloat(to.register - FLOATS, from.register - FLOATS);
        } else if (to.register >= FLOATS) {
            self.out.asm.floatFromBits(to.register - FLOATS, from.register, false);
        } else if (from.register >= FLOATS) {
            self.out.asm.floatToBits(to.register, from.register - FLOATS, false);
        } else {
            self.out.asm.move(to.register, from.register);
        }
    }

    // Make several moves at once: each reads its place before another one
    // writes there.
    private function moveAll(self: &mut Emitter, given: Vector<Move>): void {
        let moves = given;
        moves.retain((move) => move.to.kind != PlaceKind.Nothing && !Emitter.isSame(move.to, move.from));
        while (!moves.isEmpty()) {
            const ready = (0..moves.length).find((n) => {
                const to = moves[n].to;
                return !(0..moves.length).some((k) => k != n && Emitter.isSame(moves[k].from, to));
            });
            if (ready != null) {
                const move = moves.removeAt(ready!);
                self.moveOne(move);
                continue;
            }
            // All of them wait for each other.
            const place = moves[0].to;
            // Only moves that read or write memory need the general register for moments.
            const isFree = place.register < FLOATS && moves.every((move) => move.from.kind == PlaceKind.Register && move.to.kind == PlaceKind.Register);
            const holder = Emitter.inRegister(isFree ? SCRATCH : self.spare + FLOATS);
            self.moveOne(Move { to: holder, from: place, value: 0 });
            for (const move of moves.iterateMut()) { if (Emitter.isSame(move.from, place)) { move.from = holder; } }
        }
    }

    private function receive(self: &mut Emitter): void {
        let moves = Vector<Move>.new();
        for (const id of &self.graph.blocks[0].code) {
            const value = self.graph.values[*id];
            if (value.op != Do.Parameter) { continue; }
            moves.push(Move { to: self.homeOf(*id), from: self.placeOf(value.number as u32, false), value: *id });
        }
        self.moveAll(moves);
    }

    // Operands

    private function second(self: &mut Emitter, id: u32): Second {
        const value = self.graph.values[id];
        if (!self.isPlaced(id)) { return Second { register: ZERO, shift: 0, how: Shift.Left, isConstant: true, value: value.number }; }
        if (self.plan.isFolded[id] && shiftOf(value.op) is Some(how)) {
            const count = how == Shift.Rotate ? value.number : self.graph.values[value.b].number;
            return Second { register: self.register(value.a), shift: count as u32, how: how, isConstant: false, value: 0 };
        }
        return Second { register: self.register(id), shift: 0, how: Shift.Left, isConstant: false, value: 0 };
    }

    private function addressOf(self: &mut Emitter, id: u32, offset: u64): Indexed {
        const value = self.graph.values[id];
        const plain = Indexed { base: 0, hasIndex: false, index: 0, shift: 0, isShort: false, isSigned: false, offset: offset as i64 };
        if (!self.plan.isFolded[id]) { return Indexed { ...plain, base: self.register(id) }; }
        if (value.op == Do.Slot) { return Indexed { ...plain, base: STACK, offset: (self.slots[value.a] as u64 + value.number + offset) as i64 }; }
        let out = Indexed { ...plain, base: self.register(value.a), hasIndex: true };
        let index = value.b;
        if (self.plan.isFolded[index] && self.graph.values[index].op == Do.ShiftLeft) {
            out.shift = self.graph.values[self.graph.values[index].b].number as u32;
            index = self.graph.values[index].a;
        }
        if (self.plan.isFolded[index]) {
            out.isShort = true;
            out.isSigned = self.graph.values[index].isSigned;
            index = self.graph.values[index].a;
        }
        out.index = self.register(index);
        return out;
    }

    private function plainAddress(self: &mut Emitter, id: u32): Address {
        const place = self.addressOf(id, 0);
        return Address { base: place.base, offset: place.offset };
    }

    // Whether an instruction keeps the result of the comparison before it.
    private function keepsFlags(self: &Emitter, op: Do): bool {
        return !self.roles.isX64 && match (op) {
            Load | Store | Add | Subtract | And | Or | Xor | ShiftLeft | ShiftRight | ShiftRightUnsigned | Multiply | Extend | Narrow | Compare | Choose | Increment | RotateRight | TakeBits | TrapIf => true,
            _ => false,
        };
    }

    // Compare, and tell what holds if the test is true.
    private function test(self: &mut Emitter, id: u32): Condition {
        const value = self.graph.values[id];
        if (!self.plan.isFolded[id]) {
            self.compared = NOTHING;
            self.out.asm.compareWith(self.register(id), Second { register: 0, shift: 0, how: Shift.Left, isConstant: true, value: 0 }, value.type == Type.Long);
            return Condition.NotEqual;
        }
        return self.compare(value);
    }

    private function compare(self: &mut Emitter, value: Value): Condition {
        const known = self.compared;
        if (value.op == Do.Compare && known.op == Do.Compare && known.a == value.a && known.b == value.b && known.size == value.size) { return conditionFrom(value.kind); }
        self.compared = value;
        const left = self.register(value.a);
        if (value.op == Do.CompareFloats) { return self.out.asm.compareFloats(conditionFrom(value.kind), left, self.register(value.b), value.size == 4); }
        const right = self.second(value.b);
        self.out.asm.compareWith(left, right, value.size == 8);
        return conditionFrom(value.kind);
    }

    // Failures

    private function callerPlace(self: &Emitter, id: u32): Place { return id == 0 ? NOWHERE : self.placeNow(id); }

    private function failure(self: &mut Emitter, value: Value): u32 {
        const key = (value.number, value.node);
        if (value.c == 0) {
            const known = self.known.get(&key);
            if (known != null) { return *known!; }
        }
        const label = self.out.asm.label();
        const nothing = Second { register: 0, shift: 0, how: Shift.Left, isConstant: false, value: 0 };
        self.failures.push(Failure {
            label: label, message: value.number, node: value.node, isIndex: false, index: nothing, length: nothing, caller: self.callerPlace(value.c),
        });
        if (value.c == 0) { self.known.set(key, label); }
        return label;
    }

    private function writeFailures(self: &mut Emitter): void {
        for (const n of 0..self.failures.length) {
            const item = self.failures[n];
            self.out.asm.place(item.label);
            if (!self.hasFrame) { self.out.asm.alignStack(); }
            let moves = Vector<Move>.new();
            const last: u32 = item.isIndex ? 2 : 1;
            if (item.caller.kind != PlaceKind.Nothing) { moves.push(Move { to: Emitter.inRegister(last), from: item.caller, value: 0 }); }
            if (item.isIndex) {
                if (!item.index.isConstant) { moves.push(Move { to: Emitter.inRegister(0), from: Emitter.inRegister(item.index.register), value: 0 }); }
                if (!item.length.isConstant) { moves.push(Move { to: Emitter.inRegister(1), from: Emitter.inRegister(item.length.register), value: 0 }); }
            }
            self.moveAll(moves);
            if (item.caller.kind == PlaceKind.Nothing) { self.out.written(last, item.node); }
            if (item.isIndex) {
                if (item.index.isConstant) { self.out.asm.setConstant(0, item.index.value, true); }
                if (item.length.isConstant) { self.out.asm.setConstant(1, item.length.value, true); }
            } else {
                self.out.messageText(0, self.graph.messages[item.message as usize]);
            }
            self.out.callKey(symbolKey(Symbol.Helper, (item.isIndex ? Helper.Index : Helper.Trap) as u32));
        }
        self.failures.clear();
    }

    // Instructions

    private function instruction(self: &mut Emitter, id: u32): void {
        const value = self.graph.values[id];
        const isLong = value.type == Type.Long;
        const isSingle = value.type == Type.Single;
        match (value.op) {
            Nothing | Phi | Parameter | Result => {},
            Constant | Float | Slot | Address | Text | Written => {
                if (self.homes.isForgotten(id)) { return; }
                const register = self.target(id);
                self.compute(value.op == Do.Float ? register + FLOATS : register, id);
            },
            Load => {
                const from = self.addressOf(value.a, value.number);
                const to = self.target(id);
                self.out.asm.loadIndexed(to, from, value.size as usize, value.isSigned, isFloat(value.type));
            },
            Store => {
                const to = self.addressOf(value.a, value.number);
                const from = self.register(value.b);
                self.out.asm.storeIndexed(from, to, value.size as usize, self.isPlaced(value.b) && isFloat(self.graph.values[value.b].type));
            },
            Copy => {
                const (to, from) = (self.plainAddress(value.a), self.plainAddress(value.b));
                self.out.asm.copy(to, from, value.number as usize);
            },
            Clear => {
                const to = self.plainAddress(value.a);
                self.out.asm.clear(to, value.number as usize);
            },
            Add | Subtract | Multiply | And | Or | Xor | ShiftLeft | ShiftRight | ShiftRightUnsigned => {
                const to = self.target(id);
                const left = self.register(value.a);
                const product = self.graph.values[value.b];
                if (self.plan.isFolded[value.b] && product.op == Do.Multiply) {
                    const (first, other) = (self.register(product.a), self.register(product.b));
                    self.out.asm.multiplyAdd(to, first, other, left, value.op == Do.Subtract, isLong);
                    return;
                }
                const right = self.second(value.b);
                self.out.asm.calculate(operationFor(value.op)!, to, left, right, isLong);
            },
            MultiplyHigh => {
                const (to, left, right) = (self.target(id), self.register(value.a), self.register(value.b));
                self.out.asm.multiplyUpper(to, left, right, value.isSigned);
            },
            Divide | Remainder => {
                const (to, left, right) = (self.target(id), self.register(value.a), self.register(value.b));
                self.out.asm.divideBy(to, left, right, value.isSigned, isLong, value.op == Do.Remainder);
            },
            AddChecked | SubtractChecked | MultiplyChecked => {
                const (to, left) = (self.target(id), self.register(value.a));
                const right = self.second(value.b);
                const condition = self.out.asm.calculateChecked(operationFor(value.op)!, to, left, right, value.size as usize, value.isSigned);
                const label = self.failure(value);
                self.out.asm.jumpIf(condition, label);
            },
            Extend => {
                const (to, from) = (self.target(id), self.register(value.a));
                self.out.asm.extendTo(to, from, value.size as usize, value.isSigned, isLong);
            },
            Narrow => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.move(to, from); },
            Compare | CompareFloats => {
                const to = self.target(id);
                const condition = self.compare(value);
                self.out.asm.set(to, condition);
            },
            Choose if (value.type == Type.Vector) => {
                const (to, mask, yes, no) = (self.target(id), self.register(value.a), self.register(value.b), self.register(value.c));
                self.out.asm.chooseLanes(to, mask, yes, no);
            },
            Choose => {
                const (to, yes, no) = (self.target(id), self.register(value.b), self.register(value.c));
                const condition = self.test(value.a);
                self.out.asm.choose(to, condition, yes, no, isFloat(value.type), isLong || value.type == Type.Double);
            },
            CountBits => {
                const (to, from) = (self.target(id), self.register(value.a));
                const what = match (value.kind) { 0 => BitCount.Ones, 1 => BitCount.Leading, _ => BitCount.Trailing };
                self.out.asm.countBitsOf(what, to, from, value.size as usize);
            },
            SwapBytes => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.swapBytes(to, from, value.size as usize); },
            Increment => {
                const (to, from) = (self.target(id), self.register(value.b));
                const condition = self.test(value.a);
                self.out.asm.increment(to, from, condition, isLong);
            },
            RotateRight => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.rotateRight(to, from, value.number as u32, isLong); },
            TakeBits => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.takeBits(to, from, value.kind as u32, value.number as u32, value.size == 8); },
            Lanes => {
                const (to, left, right) = (self.target(id), self.register(value.a), self.register(value.b));
                self.out.asm.calculateLanes(laneWorkFrom(value.kind), to, left, right, value.size as usize);
            },
            ShiftLanes => {
                const (to, from, count) = (self.target(id), self.register(value.a), self.register(value.b));
                self.out.asm.shiftLanes(to, from, count, value.size as usize, value.kind == 0, value.isSigned);
            },
            Spread => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.spread(to, from, value.size as usize, isFloat(self.graph.values[value.a].type)); },
            JoinLanes => { const (to, first, second) = (self.target(id), self.register(value.a), self.register(value.b)); self.out.asm.joinLanes(to, first, second, value.size as usize); },
            TakeLane => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.takeLane(to, from, value.kind as u32, value.size as usize); },
            AnyLane => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.anyLane(to, from); },
            SumPairs => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.sumPairs(to, from, value.size as usize, value.kind as usize, value.isSigned); },
            SumLanes => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.sumLanes(to, from, value.size as usize, laneWorkFrom(value.kind)); },
            FloatAdd | FloatSubtract | FloatMultiply | FloatDivide => {
                const (to, left, right) = (self.target(id), self.register(value.a), self.register(value.b));
                const operation = match (value.op) {
                    FloatAdd => FloatOperation.Add, FloatSubtract => FloatOperation.Subtract, FloatMultiply => FloatOperation.Multiply, _ => FloatOperation.Divide,
                };
                self.out.asm.computeFloats(operation, to, left, right, isSingle);
            },
            FloatNegate => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.negateFloat(to, from, isSingle); },
            Root | Absolute | Floor | Ceiling | Truncate | Round => {
                const (to, from) = (self.target(id), self.register(value.a));
                const change = match (value.op) {
                    Root => FloatChange.Root, Absolute => FloatChange.Absolute, Floor => FloatChange.Floor, Ceiling => FloatChange.Ceiling,
                    Truncate => FloatChange.Truncate, _ => FloatChange.Round,
                };
                self.out.asm.changeFloat(change, to, from, isSingle);
            },
            Convert => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.convertFloat(to, from, isSingle); },
            FromInteger => {
                const (to, from) = (self.target(id), self.register(value.a));
                self.out.asm.integerToFloat(to, from, value.isSigned, value.size == 8, isSingle);
            },
            ToInteger => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.floatToInteger(to, from, value.isSigned); },
            FromBits => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.floatFromBits(to, from, isSingle); },
            ToBits => { const (to, from) = (self.target(id), self.register(value.a)); self.out.asm.floatToBits(to, from, value.type == Type.Short); },
            Call | CallPointer => { self.call(id, value); },
            TrapIf => {
                const label = self.failure(value);
                const test = self.graph.values[value.a];
                if (self.plan.isFolded[value.a] && self.isZeroTest(test)) {
                    const (register, isLong) = (self.register(test.a), test.size == 8);
                    if (test.kind == Condition.NotEqual as u8) { self.out.asm.jumpIfSomething(register, isLong, label); } else { self.out.asm.jumpIfNothing(register, isLong, label); }
                } else if (self.plan.isFolded[value.a]) {
                    const condition = self.test(value.a);
                    self.out.asm.jumpIf(condition, label);
                } else {
                    self.out.asm.jumpIfSomething(self.register(value.a), self.graph.values[value.a].type == Type.Long, label);
                }
            },
            TrapIndex => {
                const (index, length) = (self.second(value.a), self.second(value.b));
                const label = self.out.asm.label();
                self.failures.push(Failure { label: label, message: 0, node: value.node, isIndex: true, index: index, length: length, caller: self.callerPlace(value.c) });
                if (index.isConstant) {
                    self.out.asm.compareWith(length.register, index, true);
                    self.out.asm.jumpIf(Condition.BelowEqual, label);
                } else {
                    self.out.asm.compareWith(index.register, length, true);
                    self.out.asm.jumpIf(Condition.AboveEqual, label);
                }
            },
            Trap => { const label = self.failure(value); self.out.asm.jump(label); },
            Atomic => { self.atomic(id, value); },
            Fence => { self.out.asm.fence(); },
        }
    }

    private function atomic(self: &mut Emitter, id: u32, value: Value): void {
        const operation = match (value.kind) {
            0 => Atomic.Load, 1 => Atomic.Store, 2 => Atomic.Swap, 3 => Atomic.Add, 4 => Atomic.Subtract, 5 => Atomic.And, 6 => Atomic.Or, _ => Atomic.CompareSwap,
        };
        const pointer = self.register(value.a);
        let first = value.b == 0 ? 0 as u32 : self.register(value.b);
        const other = value.c == 0 ? 0 as u32 : self.register(value.c);
        if (operation == Atomic.CompareSwap && !self.roles.isX64 && value.size < 8) {
            // The comparison looks at all bits.
            self.out.asm.extendTo(12, first, 4, value.isSigned, true);
            first = 12;
        }
        self.out.asm.atomic(operation, pointer, first, other, value.size as usize, value.isSigned);
        if (operation != Atomic.Store) { self.out.asm.move(self.target(id), 9); }
    }

    private function call(self: &mut Emitter, id: u32, value: Value): void {
        let moves = Vector<Move>.new();
        const list = &self.graph.lists[value.list];
        for (let n: usize = 0; n < list.length; n += 2) { moves.push(self.moveOf(self.placeOf(list[n], true), list[n + 1])); }
        const callee = self.out.asm.canonical(self.callee);
        if (value.op == Do.CallPointer) { moves.push(self.moveOf(Emitter.inRegister(callee), value.a)); }
        self.moveAll(moves);
        if (value.op == Do.CallPointer) { self.out.asm.call(callee); } else { self.out.callKey(self.wanted(value.number)); }
        let results = Vector<Move>.new();
        for (const own of &self.graph.blocks[value.block].code) {
            const result = self.graph.values[*own];
            if (result.op != Do.Result || result.a != id) { continue; }
            results.push(Move { to: self.homeOf(*own), from: self.placeOf(result.number as u32, false), value: *own });
        }
        self.moveAll(results);
    }

    // The end of a block

    // The moves for the choices of the next block.
    private function movesTo(self: &Emitter, block: u32): Vector<Move> {
        const next = self.graph.blocks[block].yes;
        let moves = Vector<Move>.new();
        const at = self.graph.blocks[next].from.iterate().findIndex((from) => *from == block) ?? return moves;
        for (const own of &self.graph.blocks[next].code) {
            const value = self.graph.values[*own];
            if (value.op != Do.Phi) { continue; }
            const given = self.graph.lists[value.list][at];
            if (self.homes.groups[given] == self.homes.groups[*own]) { continue; }
            moves.push(self.moveOf(self.homeOf(*own), given));
        }
        moves.retain((move) => move.to.kind != PlaceKind.Nothing && !Emitter.isSame(move.to, move.from));
        return moves;
    }

    // Where a jump to a block ends up.
    private function destination(self: &mut Emitter, block: u32): u32 {
        let own = block;
        for (const _ of 0..8) {
            const item = &self.graph.blocks[own];
            if (item.end != End.Jump || own == self.plan.entrance && own != 0 || item.yes == own || !item.code.iterate().every((id) => self.homes.numbers[*id] == 0xFFFFFFFF)) { break; }
            const before = self.number;
            self.number = self.homes.ends[own];
            const isEmpty = self.movesTo(own).isEmpty();
            self.number = before;
            if (!isEmpty) { break; }
            own = item.yes;
        }
        return own;
    }

    // Returns whether the function can end in its shared last part.
    private function end(self: &mut Emitter, block: u32): bool {
        const source = &self.graph.blocks[block];
        const last = source.code.isEmpty() ? 0 as u32 : source.code[source.code.length - 1];
        const (end, test, first, second, list) = (source.end, source.test, source.yes, source.no, source.list);
        match (end) {
            Jump => {
                const moves = self.movesTo(block);
                self.moveAll(moves);
                const next = self.targets[first];
                if (!self.isNext(next)) { self.out.asm.jump(self.labels[next]); }
            },
            Branch => {
                const (yes, no) = (self.targets[first], self.targets[second]);
                if (self.isNext(no)) {
                    self.jumpIf(test, yes, true);
                } else if (!self.isNext(yes) && self.homes.starts[yes] <= self.homes.starts[block]) {
                    // Another round of a loop is more likely than its end.
                    self.jumpIf(test, yes, true);
                    self.out.asm.jump(self.labels[no]);
                } else {
                    self.jumpIf(test, no, false);
                    if (!self.isNext(yes)) { self.out.asm.jump(self.labels[yes]); }
                }
            },
            Return => {
                let moves = Vector<Move>.new();
                const given = &self.graph.lists[list];
                for (let n: usize = 0; n < given.length; n += 2) { moves.push(self.moveOf(self.placeOf(given[n], true), given[n + 1])); }
                self.moveAll(moves);
                if (self.saved.length <= 2 || !self.isReady) { self.finish(); return false; }
                if (self.next != 0) { self.out.asm.jump(self.leave); }
                return true;
            },
            _ => {
                if (self.graph.values[last].op != Do.Trap) { self.out.asm.stop(); }
            },
        }
        return false;
    }

    // Whether a comparison only asks if something is zero.
    private function isZeroTest(self: &Emitter, value: Value): bool {
        if (value.op != Do.Compare || value.kind != Condition.Equal as u8 && value.kind != Condition.NotEqual as u8 || !self.plan.isFolded[value.b]) { return false; }
        const right = self.graph.values[value.b];
        return right.op == Do.Constant && right.number == 0;
    }

    private function isNext(self: &Emitter, block: u32): bool { return self.next != 0 && block == self.next; }

    private function jumpIf(self: &mut Emitter, test: u32, block: u32, isTrue: bool): void {
        const label = self.labels[block];
        const value = self.graph.values[test];
        if (self.plan.isFolded[test] && self.isZeroTest(value)) {
            const (register, isLong) = (self.register(value.a), value.size == 8);
            if (isTrue == (value.kind == Condition.NotEqual as u8)) { self.out.asm.jumpIfSomething(register, isLong, label); } else { self.out.asm.jumpIfNothing(register, isLong, label); }
            return;
        }
        if (self.plan.isFolded[test]) {
            const condition = self.test(test);
            self.out.asm.jumpIf(isTrue ? condition : opposite(condition), label);
            return;
        }
        const (register, isLong) = (self.register(test), self.graph.values[test].type == Type.Long);
        if (isTrue) { self.out.asm.jumpIfSomething(register, isLong, label); } else { self.out.asm.jumpIfNothing(register, isLong, label); }
    }
}
