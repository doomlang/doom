// Writes instructions of 64-bit ARM processors.
//
// The registers 14 to 17 and the vector registers 16 and 17 belong to this
// file. Addresses that callers pass never use them as a base.
import {
    Address, at, Atomic, Bank, BitCount, Changes, Condition, FloatChange, FloatOperation, FRAME, Indexed, inStack, LaneWork, Machine, NO_CHANGES, opposite, Operation,
    pieces, Roles, Second, STACK, Work, ZERO, Shift,
} from "./machine.dm";
import { sliceFrom, truncate } from "std/core/intrinsics";

// Instructions that compute a register from two others.
const ADD: u32 = 0x8B000000;
const ADD_FLAGS: u32 = 0xAB000000;
const SUBTRACT: u32 = 0xCB000000;
const SUBTRACT_FLAGS: u32 = 0xEB000000;
const SUBTRACT_CARRY_FLAGS: u32 = 0xFA000000;
const AND: u32 = 0x8A000000;
const OR: u32 = 0xAA000000;
const OR_NOT: u32 = 0xAA200000;
const XOR: u32 = 0xCA000000;
const MULTIPLY: u32 = 0x9B007C00;
const MULTIPLY_HIGH: u32 = 0x9B407C00;
const MULTIPLY_HIGH_UNSIGNED: u32 = 0x9BC07C00;
const DIVIDE: u32 = 0x9AC00C00;
const DIVIDE_UNSIGNED: u32 = 0x9AC00800;
const SHIFT_LEFT: u32 = 0x9AC02000;
const SHIFT_RIGHT_UNSIGNED: u32 = 0x9AC02400;
const SHIFT_RIGHT: u32 = 0x9AC02800;
// The same for floats with 64 bits.
const FLOAT_ADD: u32 = 0x1E602800;
const FLOAT_SUBTRACT: u32 = 0x1E603800;
const FLOAT_MULTIPLY: u32 = 0x1E600800;
const FLOAT_DIVIDE: u32 = 0x1E601800;
// Instructions that compute a register from another one.
const LEADING_ZEROS: u32 = 0xDAC01000;
const SWAP_BYTES: u32 = 0xDAC00C00;
const SWAP_BYTES_32: u32 = 0x5AC00800;
const REVERSE_BITS: u32 = 0xDAC00000;
const VECTOR_MOVE: u32 = 0x4EA01C00;
const FLOAT_NEGATE: u32 = 0x1E614000;
const FLOAT_WIDEN: u32 = 0x1E22C000;
const FLOAT_NARROW: u32 = 0x1E624000;
const FLOAT_FROM_SIGNED: u32 = 0x9E620000;
const FLOAT_FROM_UNSIGNED: u32 = 0x9E630000;
const FLOAT_TO_SIGNED: u32 = 0x9E780000;
const FLOAT_TO_UNSIGNED: u32 = 0x9E790000;
const FLOAT_FROM_BITS: u32 = 0x9E670000;
const FLOAT_TO_BITS: u32 = 0x9E660000;
const FLOAT_FROM_BITS_32: u32 = 0x1E270000;
// Turns an instruction for floats with 64 bits into the one for 32 bits.
const SINGLE: u32 = 0x00400000;

const NO_OPERATION: u32 = 0xD503201F;
const RETURN: u32 = 0xD65F03C0;
const CALL: u32 = 0x94000000;

const NOWHERE: u32 = 0xFFFFFFFF;

// A jump whose distance is known at the end of the function.
struct Jump {
    at: u32;
    label: u32;
}

export struct Arm64 implements Machine {
    code: Vector<u32>;
    // Where the labels of the current function are.
    private labels: Vector<u32>;
    private jumps: Vector<Jump>;
    private tooFar: bool;
    // Whether two accesses to memory can become one.
    private joins: bool;
    // Instructions before this one have to stay as they are.
    private settled: usize;

    function new(): Arm64 {
        return Arm64 { code: Vector.new(), labels: Vector.new(), jumps: Vector.new(), tooFar: false, joins: false, settled: 0 };
    }

    private function emit(self: &mut Arm64, word: u32): void {
        self.code.push(word);
    }

    function roles(self: &Arm64): Roles {
        return Roles { isX64: false, result: 0, indirect: 8, saved: 10, savedVectors: 8, lastSpare: 14 };
    }

    function position(self: &Arm64): usize { return self.code.length * 4; }

    function bytes(self: &Arm64): Vector<u8> {
        if (self.code.isEmpty()) { return Vector.new(); }
        // The processor stores the lowest byte first, as the instructions need it.
        return Vector.from(unsafe { sliceFrom(&self.code[0] as *const u32 as *const u8, self.code.length * 4) });
    }

    function isTooFar(self: &Arm64): bool { return self.tooFar; }

    // Functions

    function debugNumber(self: &Arm64, register: u32): u32 { return register >= 32 ? register + 32 : register; }

    function enter(self: &mut Arm64): usize {
        self.emit(0xA9BF7BFD);
        self.add(FRAME, STACK, 0);
        for (const _ of 0..3) { self.emit(NO_OPERATION); }
        return self.position() - 12;
    }

    function reserve(self: &mut Arm64, position: usize, size: usize): usize | null {
        if (size == 0) { return null; }
        const first = position / 4;
        if (size < 4096) {
            self.code[first] = 0xD1000000 | size as u32 << 10 | STACK << 5 | STACK;
            return null;
        }
        self.code[first] = 0xD2800000 | (size & 0xFFFF) as u32 << 5 | 16;
        self.code[first + 1] = 0xF2A00000 | (size >> 16 & 0xFFFF) as u32 << 5 | 16;
        self.code[first + 2] = CALL;
        return position + 8;
    }

    function leave(self: &mut Arm64): void {
        self.add(STACK, FRAME, 0);
        self.emit(0xA8C17BFD);
        self.emit(RETURN);
    }

    function enterSmall(self: &mut Arm64): void {
        self.emit(0xA9BE7BFD);
        self.add(FRAME, STACK, 0);
        self.pair(false, 19, 20, inStack(16));
    }

    function leaveSmall(self: &mut Arm64): void {
        self.pair(true, 19, 20, inStack(16));
        self.emit(0xA8C27BFD);
        self.emit(RETURN);
    }

    // The size is in register 16.
    function probe(self: &mut Arm64): void {
        self.add(17, STACK, 0);
        const (again, end) = (self.label(), self.label());
        self.place(again);
        self.compareConstant(16, 4095);
        self.jumpIf(Condition.BelowEqual, end);
        self.add(17, 17, -4096);
        self.store(ZERO, at(17), 8);
        self.add(16, 16, -4096);
        self.jump(again);
        self.place(end);
        self.computeWord(SUBTRACT, 17, 17, 16);
        self.store(ZERO, at(17), 8);
        self.add(STACK, 17, 0);
        self.emit(RETURN);
    }

    function stop(self: &mut Arm64): void { self.emit(0xD4200020); }

    // What is filled in later

    function callLater(self: &mut Arm64): usize {
        self.emit(CALL);
        return self.position() - 4;
    }

    function addressLater(self: &mut Arm64, to: u32, isLoaded: bool): usize {
        self.emit(0x90000000 | to);
        self.emit((isLoaded ? 0xF9400000 as u32 : 0x91000000) | to << 5 | to);
        return self.position() - 8;
    }

    function textLater(self: &mut Arm64, to: u32): usize {
        self.emit(0x10000000 | to);
        return self.position() - 4;
    }

    function fillText(self: &mut Arm64, position: usize, target: usize): void {
        const distance = target - position;
        if (distance >= 1048576) { self.tooFar = true; }
        const bits = truncate<u32, usize>(distance);
        self.code[position / 4] |= (bits & 3) << 29 | (bits >> 2 & 0x7FFFF) << 5;
    }

    // Labels

    function label(self: &mut Arm64): u32 {
        self.labels.push(NOWHERE);
        return self.labels.length as u32 - 1;
    }

    function place(self: &mut Arm64, label: u32): void {
        self.labels[label] = self.code.length as u32;
        self.settle();
    }

    private function jumpTo(self: &mut Arm64, word: u32, label: u32): void {
        self.jumps.push(Jump { at: self.code.length as u32, label: label });
        self.emit(word);
    }

    function jump(self: &mut Arm64, label: u32): void { self.jumpTo(0x14000000, label); }

    function jumpIf(self: &mut Arm64, condition: Condition, label: u32): void {
        self.jumpTo(0x54000000 | codeOf(condition), label);
    }

    function jumpIfZero(self: &mut Arm64, register: u32, label: u32): void { self.jumpTo(0xB4000000 | register, label); }

    function jumpIfNotZero(self: &mut Arm64, register: u32, label: u32): void { self.jumpTo(0xB5000000 | register, label); }

    // Fill in the distances of all jumps of a function.
    function finish(self: &mut Arm64): void {
        for (const jump of &self.jumps) {
            const distance = self.labels[jump.label] as i64 - jump.at as i64;
            const word = self.code[jump.at];
            if ((word & 0x7C000000) == 0x14000000) {
                self.code[jump.at] = word | truncate<u32, i64>(distance) & 0x03FFFFFF;
            } else {
                if (distance < -262144 || distance > 262143) { self.tooFar = true; }
                self.code[jump.at] = word | (truncate<u32, i64>(distance) & 0x7FFFF) << 5;
            }
        }
        self.jumps.clear();
        self.labels.clear();
    }

    // Registers

    function move(self: &mut Arm64, to: u32, from: u32): void {
        if (to != from) { self.emit(OR | from << 16 | ZERO << 5 | to); }
    }

    function constant(self: &mut Arm64, to: u32, value: u64): void {
        let (zeros, ones) = (0, 0);
        for (const i of 0..4) {
            const part = value >> (i * 16) as u64 & 0xFFFF;
            if (part == 0) { zeros += 1; }
            if (part == 0xFFFF) { ones += 1; }
        }
        const isInverted = ones > zeros;
        const skipped: u64 = isInverted ? 0xFFFF : 0;
        let isFirst = true;
        for (const i of 0..4) {
            const part = value >> (i * 16) as u64 & 0xFFFF;
            if (part == skipped) { continue; }
            const word: u32 = !isFirst ? 0xF2800000 : isInverted ? 0x92800000 : 0xD2800000;
            const bits = isFirst && isInverted ? part ^ 0xFFFF : part;
            self.emit(word | i as u32 << 21 | bits as u32 << 5 | to);
            isFirst = false;
        }
        if (isFirst) { self.emit((isInverted ? 0x92800000 as u32 : 0xD2800000) | to); }
    }

    private function computeWord(self: &mut Arm64, operation: u32, to: u32, left: u32, right: u32): void {
        self.emit(operation | right << 16 | left << 5 | to);
    }

    function compute(self: &mut Arm64, operation: Operation, to: u32, left: u32, right: u32): void {
        self.computeWord(match (operation) {
            Add => ADD,
            Subtract => SUBTRACT,
            Multiply => MULTIPLY,
            MultiplyHigh => MULTIPLY_HIGH_UNSIGNED,
            And => AND,
            Or => OR,
            Xor => XOR,
            ShiftLeft => SHIFT_LEFT,
            ShiftRight => SHIFT_RIGHT,
            ShiftRightUnsigned => SHIFT_RIGHT_UNSIGNED,
        }, to, left, right);
    }

    function invert(self: &mut Arm64, to: u32, from: u32): void { self.computeWord(OR_NOT, to, ZERO, from); }

    function checked(self: &mut Arm64, operation: Operation, to: u32, left: u32, right: u32, size: usize, isSigned: bool): Condition {
        if (size < 8) {
            // The exact result fits into 64 bits.
            self.compute(operation, to, left, right);
            self.compareReduced(to, size, isSigned);
            return Condition.NotEqual;
        }
        if (operation == Operation.Multiply) {
            // The upper half only repeats the sign, or is zero.
            self.computeWord(isSigned ? MULTIPLY_HIGH : MULTIPLY_HIGH_UNSIGNED, 13, left, right);
            self.computeWord(MULTIPLY, to, left, right);
            // Compare with the sign of the result, or with zero.
            self.emit(SUBTRACT_FLAGS | (isSigned ? 2 << 22 | to << 16 | 63 << 10 : ZERO << 16) | 13 << 5 | ZERO);
            return Condition.NotEqual;
        }
        const isPlus = operation == Operation.Add;
        self.computeWord(isPlus ? ADD_FLAGS : SUBTRACT_FLAGS, to, left, right);
        return isSigned ? Condition.Overflow : isPlus ? Condition.AboveEqual : Condition.Below;
    }

    function divide(self: &mut Arm64, to: u32, left: u32, right: u32, isSigned: bool): void {
        self.computeWord(isSigned ? DIVIDE : DIVIDE_UNSIGNED, to, left, right);
    }

    function remainder(self: &mut Arm64, to: u32, left: u32, right: u32, isSigned: bool): void {
        self.divide(13, left, right, isSigned);
        // to = left - quotient * right
        self.emit(0x9B008000 | right << 16 | left << 10 | 13 << 5 | to);
    }

    function addScaled(self: &mut Arm64, to: u32, base: u32, index: u32, size: usize): void {
        if (size != 0 && (size & (size - 1)) == 0) {
            self.emit(ADD | index << 16 | (size as u64).trailingZeros() as u32 << 10 | base << 5 | to);
        } else {
            self.constant(17, size as u64);
            self.emit(0x9B000000 | 17 << 16 | base << 10 | index << 5 | to);
        }
    }

    function decrement(self: &mut Arm64, register: u32): void { self.emit(0xF1000400 | register << 5 | register); }

    private function convert(self: &mut Arm64, operation: u32, to: u32, from: u32): void {
        self.emit(operation | from << 5 | to);
    }

    function compare(self: &mut Arm64, left: u32, right: u32): void {
        self.computeWord(SUBTRACT_FLAGS, ZERO, left, right);
    }

    // Compare with a small constant.
    function compareConstant(self: &mut Arm64, left: u32, value: u64): void {
        // This instruction would read the stack pointer instead of zero.
        if (value < 4096 && left != ZERO) {
            self.emit(0xF1000000 | value as u32 << 10 | left << 5 | ZERO);
        } else {
            self.constant(17, value);
            self.compare(left, 17);
        }
    }

    function compareShort(self: &mut Arm64, left: u32, value: u32): void { self.emit(0x71000000 | value << 10 | left << 5 | ZERO); }

    function compareWide(self: &mut Arm64, low: u32, high: u32, otherLow: u32, otherHigh: u32, isEquality: bool): void {
        self.compare(low, otherLow);
        if (isEquality) {
            // Compare the upper halves only if the lower ones are equal.
            self.emit(0xFA400000 | otherHigh << 16 | codeOf(Condition.Equal) << 12 | high << 5);
        } else {
            self.computeWord(SUBTRACT_CARRY_FLAGS, ZERO, high, otherHigh);
        }
    }

    function compareFloats(self: &mut Arm64, relation: Condition, left: u32, right: u32, isSingle: bool): Condition {
        self.emit((isSingle ? 0x1E202000 as u32 : 0x1E602000) | right << 16 | left << 5);
        return match (relation) { Less => Condition.Negative, LessEqual => Condition.BelowEqual, _ => relation };
    }

    // Compare a register with itself reduced to an integer of a few bytes.
    function compareReduced(self: &mut Arm64, register: u32, size: usize, isSigned: bool): void {
        self.emit(0xEB200000 | register << 16 | extension(size, isSigned) << 13 | register << 5 | ZERO);
    }

    function set(self: &mut Arm64, to: u32, condition: Condition): void {
        self.emit(0x9A9F07E0 | codeOf(opposite(condition)) << 12 | to);
    }

    // Keep the low bytes and fill the others with zeros or the sign.
    function extend(self: &mut Arm64, to: u32, from: u32, size: usize, isSigned: bool): void {
        if (size >= 8) {
            self.move(to, from);
        } else {
            self.emit((isSigned ? 0x93400000 as u32 : 0xD3400000) | (size as u32 * 8 - 1) << 10 | from << 5 | to);
        }
    }

    function shiftRight(self: &mut Arm64, to: u32, from: u32, count: u32, isSigned: bool): void {
        self.emit((isSigned ? 0x9340FC00 as u32 : 0xD340FC00) | count << 16 | from << 5 | to);
    }

    // Both registers can be the stack pointer.
    function add(self: &mut Arm64, to: u32, from: u32, distance: i64): void {
        const size = truncate<u64, i64>(distance < 0 ? 0 - distance : distance);
        const word: u32 = distance < 0 ? 0xD1000000 : 0x91000000;
        if (size < 4096) {
            if (size == 0 && to == from) { return; }
            self.emit(word | size as u32 << 10 | from << 5 | to);
        } else if (size < 16777216) {
            self.emit(word | 1 << 22 | (size >> 12) as u32 << 10 | from << 5 | to);
            if ((size & 4095) != 0) { self.emit(word | (size & 4095) as u32 << 10 | to << 5 | to); }
        } else {
            self.constant(17, truncate<u64, i64>(distance));
            self.emit(0x8B206000 | 17 << 16 | from << 5 | to);
        }
    }

    function addressOf(self: &mut Arm64, to: u32, place: Address): void { self.add(to, place.base, place.offset); }

    function call(self: &mut Arm64, register: u32): void { self.emit(0xD63F0000 | register << 5); }

    // Memory

    private function access(self: &mut Arm64, word: u32, register: u32, place: Address, size: usize): void {
        const (distance, unit) = (place.offset, size as i64);
        const rest = place.base << 5 | register;
        if (distance >= 0 && distance % unit == 0 && distance / unit < 4096) {
            const whole = word | (distance / unit) as u32 << 10 | rest;
            if (!self.joins || self.settled == self.code.length || !self.join(whole)) { self.emit(whole); }
        } else if (distance >= -256 && distance < 256) {
            self.emit(word ^ 0x01000000 | (truncate<u32, i64>(distance) & 0x1FF) << 12 | rest);
        } else {
            self.constant(17, truncate<u64, i64>(distance));
            self.emit(word ^ 0x01000000 | 0x00206800 | 17 << 16 | rest);
        }
    }

    function joinAccesses(self: &mut Arm64, isOn: bool): void {
        self.joins = isOn;
        self.settle();
    }

    function settle(self: &mut Arm64): void { self.settled = self.code.length; }

    // Make one instruction of the last one and another one if they access
    // memory next to each other.
    private function join(self: &mut Arm64, next: u32): bool {
        const last = self.code[self.code.length - 1];
        if (((last ^ next) & 0xFFC003E0) != 0) { return false; }
        const word: u32 = match (next & 0xFFC00000) {
            0xB9000000 => 0x29000000, 0xB9400000 => 0x29400000, 0xF9000000 => 0xA9000000, 0xF9400000 => 0xA9400000,
            0xBD000000 => 0x2D000000, 0xBD400000 => 0x2D400000, 0xFD000000 => 0x6D000000, 0xFD400000 => 0x6D400000,
            0x3D800000 => 0xAD000000, 0x3DC00000 => 0xAD400000, _ => { return false; },
        };
        const (first, second) = (last >> 10 & 0xFFF, next >> 10 & 0xFFF);
        const (low, high) = first < second ? (last, next) : (next, last);
        if (first.max(second) - first.min(second) != 1 || first.min(second) > 63) { return false; }
        const isLoad = (word & 0x00400000) != 0;
        const isInteger = (word & 0x04000000) == 0;
        // The second load would have used or replaced what the first one loads.
        if (isLoad && ((last & 31) == (next & 31) || isInteger && (last & 31) == (next >> 5 & 31))) { return false; }
        self.code[self.code.length - 1] = word | first.min(second) << 15 | (high & 31) << 10 | low & 0x3FF;
        self.settle();
        return true;
    }

    // Load an integer and extend it to 64 bits.
    function load(self: &mut Arm64, to: u32, from: Address, size: usize, isSigned: bool): void {
        const word: u32 = match (size) {
            1 => isSigned ? 0x39800000 : 0x39400000,
            2 => isSigned ? 0x79800000 : 0x79400000,
            4 => isSigned ? 0xB9800000 : 0xB9400000,
            _ => 0xF9400000,
        };
        self.access(word, to, from, size);
    }

    function store(self: &mut Arm64, from: u32, to: Address, size: usize): void {
        const word: u32 = match (size) { 1 => 0x39000000, 2 => 0x79000000, 4 => 0xB9000000, _ => 0xF9000000 };
        self.access(word, from, to, size);
    }

    function loadFloat(self: &mut Arm64, to: u32, from: Address, size: usize): void {
        self.access(match (size) { 4 => 0xBD400000 as u32, 8 => 0xFD400000, _ => 0x3DC00000 }, to, from, size);
    }

    function storeFloat(self: &mut Arm64, from: u32, to: Address, size: usize): void {
        self.access(match (size) { 4 => 0xBD000000 as u32, 8 => 0xFD000000, _ => 0x3D800000 }, from, to, size);
    }

    private function pair(self: &mut Arm64, isLoad: bool, first: u32, second: u32, place: Address): void {
        self.emit((isLoad ? 0xA9400000 as u32 : 0xA9000000) | place.offset as u32 / 8 << 15 | second << 10 | place.base << 5 | first);
    }

    function copy(self: &mut Arm64, to: Address, from: Address, size: usize): void {
        if (size > 256) {
            self.addressOf(14, from);
            self.addressOf(15, to);
            self.constant(16, size as u64 / 32);
            // Two vectors at a time, and then back to the first instruction.
            self.emit(0xACC10000 | 17 << 10 | 14 << 5 | 16);
            self.emit(0xAC810000 | 17 << 10 | 15 << 5 | 16);
            self.emit(0xF1000400 | 16 << 5 | 16);
            self.emit(0x54000000 | (0x80000 - 3) << 5 | codeOf(Condition.NotEqual));
            self.copy(at(15), at(14), size % 32);
            return;
        }
        let done: usize = 0;
        while (self.joins && size - done >= 32) {
            self.loadFloat(16, from.plus(done), 16);
            self.loadFloat(17, from.plus(done + 16), 16);
            self.storeFloat(16, to.plus(done), 16);
            self.storeFloat(17, to.plus(done + 16), 16);
            done += 32;
        }
        for (const (own, part) of pieces(size - done).intoIterator()) {
            const start = done + own;
            if (part == 16) {
                self.loadFloat(16, from.plus(start), 16);
                self.storeFloat(16, to.plus(start), 16);
            } else {
                self.load(16, from.plus(start), part, false);
                self.store(16, to.plus(start), part);
            }
        }
    }

    function clear(self: &mut Arm64, to: Address, size: usize): void {
        if (size >= 16) { self.emit(0x6F00E410); }
        if (size > 256) {
            self.addressOf(15, to);
            self.constant(16, size as u64 / 32);
            self.emit(0xAC810000 | 16 << 10 | 15 << 5 | 16);
            self.emit(0xF1000400 | 16 << 5 | 16);
            self.emit(0x54000000 | (0x80000 - 2) << 5 | codeOf(Condition.NotEqual));
            self.clear(at(15), size % 32);
            return;
        }
        for (const (start, part) of pieces(size).intoIterator()) {
            if (part == 16) { self.storeFloat(16, to.plus(start), 16); } else { self.store(ZERO, to.plus(start), part); }
        }
    }

    // Floats

    function moveFloat(self: &mut Arm64, to: u32, from: u32): void { if (to != from) { self.emit(VECTOR_MOVE | from << 16 | from << 5 | to); } }

    function negateFloat(self: &mut Arm64, to: u32, from: u32, isSingle: bool): void {
        self.convert(FLOAT_NEGATE ^ (isSingle ? SINGLE : 0), to, from);
    }

    function computeFloats(self: &mut Arm64, operation: FloatOperation, to: u32, left: u32, right: u32, isSingle: bool): void {
        const word = match (operation) { Add => FLOAT_ADD, Subtract => FLOAT_SUBTRACT, Multiply => FLOAT_MULTIPLY, Divide => FLOAT_DIVIDE };
        self.computeWord(word ^ (isSingle ? SINGLE : 0), to, left, right);
    }

    function convertFloat(self: &mut Arm64, to: u32, from: u32, toSingle: bool): void { self.convert(toSingle ? FLOAT_NARROW : FLOAT_WIDEN, to, from); }

    function floatFromInteger(self: &mut Arm64, to: u32, from: u32, isSigned: bool, toSingle: bool): void {
        self.convert((isSigned ? FLOAT_FROM_SIGNED : FLOAT_FROM_UNSIGNED) ^ (toSingle ? SINGLE : 0), to, from);
    }

    function floatToInteger(self: &mut Arm64, to: u32, from: u32, isSigned: bool): void {
        self.convert(isSigned ? FLOAT_TO_SIGNED : FLOAT_TO_UNSIGNED, to, from);
    }

    function floatFromBits(self: &mut Arm64, to: u32, from: u32, isSingle: bool): void {
        self.convert(isSingle ? FLOAT_FROM_BITS_32 : FLOAT_FROM_BITS, to, from);
    }

    // Others

    function atomic(self: &mut Arm64, operation: Atomic, pointer: u32, value: u32, other: u32, size: usize, isSigned: bool): void {
        if (operation == Atomic.Load) {
            self.emit(0x08DFFC00 | sizeBits(size) | pointer << 5 | 9);
            self.extend(9, 9, size, isSigned);
            return;
        }
        if (operation == Atomic.Store) { self.emit(0x089FFC00 | sizeBits(size) | pointer << 5 | value); return; }
        // Repeat until nobody else wrote in between.
        const (again, end) = (self.label(), self.label());
        self.place(again);
        self.emit(0x085FFC00 | sizeBits(size) | pointer << 5 | 9);
        let result = value;
        if (operation == Atomic.CompareSwap) {
            self.extend(9, 9, size, isSigned);
            self.compare(9, value);
            self.jumpIf(Condition.NotEqual, end);
            result = other;
        } else if (operation != Atomic.Swap) {
            result = 12;
            self.computeWord(match (operation) { Add => ADD, Subtract => SUBTRACT, And => AND, _ => OR }, result, 9, value);
        }
        // Register 13 becomes zero unless something else wrote to the place.
        self.emit(0x0800FC00 | sizeBits(size) | 13 << 16 | pointer << 5 | result);
        self.jumpIfNotZero(13, again);
        self.place(end);
        self.extend(9, 9, size, isSigned);
    }

    function fence(self: &mut Arm64): void { self.emit(0xD5033BBF); }

    // The bytes above the size are zero.
    function countBits(self: &mut Arm64, what: BitCount, to: u32, from: u32, size: usize): void {
        match (what) {
            Ones => {
                // Vector registers can count.
                self.convert(FLOAT_FROM_BITS, 16, from);
                self.emit(0x0E205800 | 16 << 5 | 16);
                self.emit(0x0E31B800 | 16 << 5 | 16);
                self.convert(FLOAT_TO_BITS, to, 16);
            },
            Leading => {
                self.convert(LEADING_ZEROS, to, from);
                self.add(to, to, size as i64 * 8 - 64);
            },
            Trailing => {
                let value = from;
                // A bit behind the value ends the search.
                if (size < 8) {
                    self.constant(17, 1 as u64 << size as u64 * 8);
                    self.computeWord(OR, to, from, 17);
                    value = to;
                }
                self.convert(REVERSE_BITS, to, value);
                self.convert(LEADING_ZEROS, to, to);
            },
        }
    }

    // For the optimizer

    function bank(self: &Arm64): Bank {
        // 16 and 17 help with instructions, and some systems own 18.
        return Bank { usable: 0xFFFCFFFF1FF8FFFF, lost: 0xFFFF00FF0007FFFF, passing: 0xFF000001FF, callee: 9, spare: 16 };
    }

    function canonical(self: &Arm64, register: u32): u32 { return register; }

    function takesConstant(self: &Arm64, operation: Operation, value: u64, isLong: bool): bool {
        return match (operation) {
            Add | Subtract => isSum(value) || isSum(negative(value, isLong)),
            And | Or | Xor => bitmask(value, isLong) != null,
            ShiftLeft | ShiftRight | ShiftRightUnsigned => true,
            _ => false,
        };
    }

    function takesShift(self: &Arm64, operation: Operation, how: Shift, count: u32): bool {
        return match (operation) { Add | Subtract => how != Shift.Rotate, And | Or | Xor => true, _ => false };
    }

    function takesIndex(self: &Arm64, size: usize, shift: u32, isShort: bool, offset: u64): bool {
        return offset == 0 && (shift == 0 || 1 as usize << shift as usize == size);
    }

    function hasMultiplyAdd(self: &Arm64): bool { return true; }

    function changes(self: &Arm64, work: Work): Changes {
        return match (work) {
            LargeCopy | LargeClear => Changes { early: 0xC000, during: 0, late: 0 },
            Atomic => Changes { early: 0x3200, during: 0, late: 0 },
            // The upper half comes first.
            _ => NO_CHANGES,
        };
    }

    function setConstant(self: &mut Arm64, to: u32, value: u64, isLong: bool): void {
        if (isLong) {
            // How many parts a longer way has to set
            let (zeros, ones) = (4, 4);
            for (const i of 0..4 as u64) {
                const part = value >> (i * 16) & 0xFFFF;
                if (part == 0) { zeros -= 1; }
                if (part == 0xFFFF) { ones -= 1; }
            }
            const mask = bitmask(value, true);
            if (mask != null && zeros > 1 && ones > 1) { self.emit(0xB2000000 | mask! << 10 | ZERO << 5 | to); } else { self.constant(to, value); }
            return;
        }
        const own = value & 0xFFFFFFFF;
        const (low, high) = (own & 0xFFFF, own >> 16);
        if (high == 0) {
            self.emit(0x52800000 | low as u32 << 5 | to);
        } else if (low == 0) {
            self.emit(0x52A00000 | high as u32 << 5 | to);
        } else if (high == 0xFFFF) {
            self.emit(0x12800000 | (low ^ 0xFFFF) as u32 << 5 | to);
        } else if (bitmask(own, false) is Some(mask)) {
            self.emit(0x32000000 | mask << 10 | ZERO << 5 | to);
        } else {
            self.emit(0x52800000 | low as u32 << 5 | to);
            self.emit(0x72A00000 | high as u32 << 5 | to);
        }
    }

    // Both registers can be the stack pointer.
    private function sum(self: &mut Arm64, to: u32, left: u32, value: u64, isSubtraction: bool, isLong: bool, hasFlags: bool): void {
        const negated = negative(value, isLong);
        const isFitting = isSum(value);
        const own = isFitting ? value : negated;
        const word: u32 = 0x11000000 | (isSubtraction == isFitting ? 1 << 30 : 0) | (isLong ? 1 << 31 : 0) | (hasFlags ? 1 << 29 : 0);
        const bits: u32 = own < 4096 ? own as u32 << 10 : 1 << 22 | (own >> 12) as u32 << 10;
        self.emit(word | bits | left << 5 | to);
    }

    function calculate(self: &mut Arm64, operation: Operation, to: u32, left: u32, right: Second, isLong: bool): void {
        const wide: u32 = isLong ? 1 << 31 : 0;
        if (right.isConstant) {
            const (value, bits) = (right.value, isLong ? 64 as u32 : 32);
            const count = (value & 63) as u32 & (bits - 1);
            const size: u32 = isLong ? 1 << 22 : 0;
            match (operation) {
                Add | Subtract => { self.sum(to, left, value, operation == Operation.Subtract, isLong, false); },
                And | Or | Xor => {
                    const word: u32 = match (operation) { And => 0x12000000, Or => 0x32000000, _ => 0x52000000 };
                    self.emit(word | wide | (bitmask(value, isLong) ?? 0) << 10 | left << 5 | to);
                },
                ShiftLeft => { self.emit(0x53000000 | wide | size | (bits - count) % bits << 16 | (bits - 1 - count) << 10 | left << 5 | to); },
                ShiftRight => { self.emit(0x13000000 | wide | size | count << 16 | (bits - 1) << 10 | left << 5 | to); },
                _ => { self.emit(0x53000000 | wide | size | count << 16 | (bits - 1) << 10 | left << 5 | to); },
            }
            return;
        }
        const word = match (operation) {
            Add => ADD, Subtract => SUBTRACT, Multiply => MULTIPLY, MultiplyHigh => MULTIPLY_HIGH_UNSIGNED, And => AND, Or => OR, Xor => XOR,
            ShiftLeft => SHIFT_LEFT, ShiftRight => SHIFT_RIGHT, ShiftRightUnsigned => SHIFT_RIGHT_UNSIGNED,
        };
        const how: u32 = match (right.how) { Left => 0, RightUnsigned => 1, Right => 2, Rotate => 3 };
        self.computeWord(word & 0x7FFFFFFF | wide | how << 22 | right.shift << 10, to, left, right.register);
    }

    function calculateChecked(self: &mut Arm64, operation: Operation, to: u32, left: u32, right: Second, size: usize, isSigned: bool): Condition {
        const isLong = size == 8;
        if (operation == Operation.Multiply) {
            if (isLong) {
                // The upper half only repeats the sign, or is zero.
                self.computeWord(isSigned ? MULTIPLY_HIGH : MULTIPLY_HIGH_UNSIGNED, 17, left, right.register);
                self.computeWord(MULTIPLY, to, left, right.register);
                self.emit(SUBTRACT_FLAGS | (isSigned ? 2 << 22 | to << 16 | 63 << 10 : ZERO << 16) | 17 << 5 | ZERO);
                return Condition.NotEqual;
            }
            if (size == 4) {
                // The exact result fits into 64 bits.
                self.emit((isSigned ? 0x9B207C00 as u32 : 0x9BA07C00) | right.register << 16 | left << 5 | to);
                self.compareReduced(to, size, isSigned);
                return Condition.NotEqual;
            }
            self.calculate(operation, to, left, right, false);
        } else if (size >= 4) {
            const isPlus = operation == Operation.Add;
            if (right.isConstant) {
                self.sum(to, left, right.value, !isPlus, isLong, true);
            } else {
                self.computeWord((isPlus ? ADD_FLAGS : SUBTRACT_FLAGS) & 0x7FFFFFFF | (isLong ? 1 << 31 : 0) | right.shift << 10, to, left, right.register);
            }
            return isSigned ? Condition.Overflow : isPlus ? Condition.AboveEqual : Condition.Below;
        } else {
            self.calculate(operation, to, left, right, false);
        }
        self.emit(0x6B200000 | to << 16 | extension(size, isSigned) << 13 | to << 5 | ZERO);
        return Condition.NotEqual;
    }

    function multiplyAdd(self: &mut Arm64, to: u32, left: u32, right: u32, other: u32, isSubtraction: bool, isLong: bool): void {
        self.emit(0x1B000000 | (isLong ? 1 << 31 : 0) | right << 16 | (isSubtraction ? 1 << 15 : 0) | other << 10 | left << 5 | to);
    }

    function multiplyUpper(self: &mut Arm64, to: u32, left: u32, right: u32, isSigned: bool): void {
        self.computeWord(isSigned ? MULTIPLY_HIGH : MULTIPLY_HIGH_UNSIGNED, to, left, right);
    }

    function divideBy(self: &mut Arm64, to: u32, left: u32, right: u32, isSigned: bool, isLong: bool, isRemainder: bool): void {
        const word = (isSigned ? DIVIDE : DIVIDE_UNSIGNED) & 0x7FFFFFFF | (isLong ? 1 << 31 : 0);
        self.computeWord(word, isRemainder ? 17 : to, left, right);
        if (isRemainder) { self.multiplyAdd(to, 17, right, left, true, isLong); }
    }

    function compareWith(self: &mut Arm64, left: u32, right: Second, isLong: bool): void {
        if (right.isConstant) {
            self.sum(ZERO, left, right.value, true, isLong, true);
        } else {
            self.computeWord(SUBTRACT_FLAGS & 0x7FFFFFFF | (isLong ? 1 << 31 : 0) | right.shift << 10, ZERO, left, right.register);
        }
    }

    function extendTo(self: &mut Arm64, to: u32, from: u32, size: usize, isSigned: bool, isLong: bool): void {
        if (size == 4 && !isSigned) {
            self.emit(0x2A0003E0 | from << 16 | to);
        } else if (isLong) {
            self.extend(to, from, size, isSigned);
        } else if (size < 4) {
            self.emit((isSigned ? 0x13000000 as u32 : 0x53000000) | (size as u32 * 8 - 1) << 10 | from << 5 | to);
        } else {
            self.move(to, from);
        }
    }

    function choose(self: &mut Arm64, to: u32, condition: Condition, yes: u32, no: u32, isFloat: bool, isLong: bool): void {
        const word: u32 = isFloat ? 0x1E200C00 | (isLong ? 1 << 22 : 0) : 0x1A800000 | (isLong ? 1 << 31 : 0);
        self.emit(word | no << 16 | codeOf(condition) << 12 | yes << 5 | to);
    }

    function jumpIfNothing(self: &mut Arm64, register: u32, isLong: bool, label: u32): void {
        self.jumpTo(0x34000000 | (isLong ? 1 << 31 : 0) | register, label);
    }

    function jumpIfSomething(self: &mut Arm64, register: u32, isLong: bool, label: u32): void {
        self.jumpTo(0x35000000 | (isLong ? 1 << 31 : 0) | register, label);
    }

    private function accessIndexed(self: &mut Arm64, word: u32, register: u32, place: Indexed): void {
        const option: u32 = !place.isShort ? 3 : place.isSigned ? 6 : 2;
        self.emit(word ^ 0x01000000 | 0x00200800 | place.index << 16 | option << 13 | (place.shift != 0 ? 1 << 12 : 0) | place.base << 5 | register);
    }

    function loadIndexed(self: &mut Arm64, to: u32, from: Indexed, size: usize, isSigned: bool, isFloat: bool): void {
        const place = Address { base: from.base, offset: from.offset };
        if (!from.hasIndex) {
            if (isFloat) { self.loadFloat(to, place, size); } else { self.load(to, place, size, isSigned); }
            return;
        }
        const word: u32 = match (size) {
            1 => isSigned ? 0x39800000 : 0x39400000,
            2 => isSigned ? 0x79800000 : 0x79400000,
            4 => isFloat ? 0xBD400000 : isSigned ? 0xB9800000 : 0xB9400000,
            16 => 0x3DC00000,
            _ => isFloat ? 0xFD400000 : 0xF9400000,
        };
        self.accessIndexed(word, to, from);
    }

    function storeIndexed(self: &mut Arm64, from: u32, to: Indexed, size: usize, isFloat: bool): void {
        const place = Address { base: to.base, offset: to.offset };
        if (!to.hasIndex) {
            if (isFloat) { self.storeFloat(from, place, size); } else { self.store(from, place, size); }
            return;
        }
        const word: u32 = match (size) {
            1 => 0x39000000, 2 => 0x79000000, 4 => isFloat ? 0xBD000000 : 0xB9000000, 16 => 0x3D800000, _ => isFloat ? 0xFD000000 : 0xF9000000,
        };
        self.accessIndexed(word, from, to);
    }

    function countBitsOf(self: &mut Arm64, what: BitCount, to: u32, from: u32, size: usize): void {
        if (size == 8) { self.countBits(what, to, from, size); return; }
        match (what) {
            Ones => {
                self.convert(FLOAT_FROM_BITS_32, 16, from);
                self.emit(0x0E205800 | 16 << 5 | 16);
                self.emit(0x0E31B800 | 16 << 5 | 16);
                self.floatToBits(to, 16, true);
            },
            Leading => {
                self.convert(LEADING_ZEROS & 0x7FFFFFFF, to, from);
                if (size < 4) { self.add(to, to, size as i64 * 8 - 32); }
            },
            Trailing => {
                let value = from;
                if (size < 4) {
                    self.setConstant(17, 1 as u64 << size as u64 * 8, false);
                    self.computeWord(OR, to, from, 17);
                    value = to;
                }
                self.convert(REVERSE_BITS & 0x7FFFFFFF, to, value);
                self.convert(LEADING_ZEROS & 0x7FFFFFFF, to, to);
            },
        }
    }

    function swapBytes(self: &mut Arm64, to: u32, from: u32, size: usize): void {
        self.convert(size == 8 ? SWAP_BYTES : SWAP_BYTES_32, to, from);
        // The two bytes are in the upper half of 32 bits now.
        if (size == 2) { self.emit(0x53107C00 | to << 5 | to); }
    }

    function increment(self: &mut Arm64, to: u32, from: u32, condition: Condition, isLong: bool): void {
        self.emit(0x1A800400 | (isLong ? 1 << 31 : 0) | from << 16 | codeOf(opposite(condition)) << 12 | from << 5 | to);
    }

    function rotateRight(self: &mut Arm64, to: u32, from: u32, count: u32, isLong: bool): void {
        self.emit((isLong ? 0x93C00000 as u32 : 0x13800000) | from << 16 | count << 10 | from << 5 | to);
    }

    function takesBits(self: &Arm64): bool { return true; }

    function takeBits(self: &mut Arm64, to: u32, from: u32, first: u32, count: u32, isLong: bool): void {
        self.emit((isLong ? 0xD3400000 as u32 : 0x53000000) | first << 16 | (first + count - 1) << 10 | from << 5 | to);
    }

    function changeFloat(self: &mut Arm64, change: FloatChange, to: u32, from: u32, isSingle: bool): void {
        const word: u32 = match (change) {
            Root => 0x1E61C000, Absolute => 0x1E60C000, Floor => 0x1E654000, Ceiling => 0x1E64C000, Truncate => 0x1E65C000, Round => 0x1E664000,
        };
        self.convert(word ^ (isSingle ? SINGLE : 0), to, from);
    }

    function setFloat(self: &mut Arm64, to: u32, bits: u64, isSingle: bool): void {
        if (bits == 0) { self.convert(isSingle ? FLOAT_FROM_BITS_32 : FLOAT_FROM_BITS, to, ZERO); return; }
        const short = shortFloat(bits, isSingle);
        if (short != null) { self.emit((isSingle ? 0x1E201000 as u32 : 0x1E601000) | short! << 13 | to); return; }
        self.setConstant(17, bits, !isSingle);
        self.convert(isSingle ? FLOAT_FROM_BITS_32 : FLOAT_FROM_BITS, to, 17);
    }

    function integerToFloat(self: &mut Arm64, to: u32, from: u32, isSigned: bool, isLong: bool, toSingle: bool): void {
        const word = (isSigned ? FLOAT_FROM_SIGNED : FLOAT_FROM_UNSIGNED) ^ (toSingle ? SINGLE : 0);
        self.convert(isLong ? word : word & 0x7FFFFFFF, to, from);
    }

    function floatToBits(self: &mut Arm64, to: u32, from: u32, isSingle: bool): void { self.convert(isSingle ? 0x1E260000 : FLOAT_TO_BITS, to, from); }

    function enterFrame(self: &mut Arm64, size: usize): usize | null {
        self.emit(0xA9BF7BFD);
        self.add(FRAME, STACK, 0);
        if (size == 0) { return null; }
        if (size < 4096) { self.add(STACK, STACK, 0 - size as i64); return null; }
        self.constant(16, size as u64);
        return self.callLater();
    }

    function alignCode(self: &mut Arm64): void { while (self.code.length % 4 != 0) { self.emit(NO_OPERATION); } }

    function leaveDirectly(self: &mut Arm64): void { self.emit(RETURN); }

    function pushPair(self: &mut Arm64, first: u32, second: u32, size: usize, isLoad: bool): void {
        const isFloat = first >= 32;
        const distance = (isLoad ? size as u32 / 8 : 128 - size as u32 / 8) << 15;
        const word = (isFloat ? 0x6C000000 as u32 : 0xA8000000) | (isLoad ? 0xC00000 : 0x1800000);
        self.emit(word | distance | (second & 31) << 10 | STACK << 5 | first & 31);
    }

    function canPush(self: &Arm64, first: u32, second: u32, size: usize): bool { return (first >= 32) == (second >= 32) && size <= 504; }

    function leavePlain(self: &mut Arm64): void {
        self.emit(0xA8C17BFD);
        self.emit(RETURN);
    }

    function movePair(self: &mut Arm64, first: u32, second: u32, place: Address, isLoad: bool): bool {
        const isFloat = first >= 32;
        if (isFloat != (second >= 32) || place.offset % 8 != 0 || place.offset < -512 || place.offset > 504) { return false; }
        const word = (isFloat ? 0x6D000000 as u32 : 0xA9000000) | (isLoad ? 0x400000 : 0);
        self.emit(word | (place.offset / 8 & 127) as u32 << 15 | (second & 31) << 10 | place.base << 5 | first & 31);
        return true;
    }

    function hasLanes(self: &Arm64, work: LaneWork, size: usize): bool { return match (work) {
        Multiply | Minimum | Maximum | MinimumUnsigned | MaximumUnsigned => size < 8,
        MultiplyWide => false,
        _ => true,
    }; }

    function calculateLanes(self: &mut Arm64, work: LaneWork, to: u32, left: u32, right: u32, size: usize): void {
        const unit = size.trailingZeros() as u32;
        const isDouble = size == 8;
        const word: u32 = match (work) {
            Add => 0x4E208400 | unit << 22,
            Subtract => 0x6E208400 | unit << 22,
            Multiply => 0x4E209C00 | unit << 22,
            And => 0x4E201C00,
            Or => 0x4EA01C00,
            Xor => 0x6E201C00,
            FloatAdd => isDouble ? 0x4E60D400 : 0x4E20D400,
            FloatSubtract => isDouble ? 0x4EE0D400 : 0x4EA0D400,
            FloatMultiply => isDouble ? 0x6E60DC00 : 0x6E20DC00,
            FloatDivide => isDouble ? 0x6E60FC00 : 0x6E20FC00,
            // Only x86-64 has this one.
            MultiplyWide => 0,
            Equal => 0x6E208C00 | unit << 22,
            Less => 0x4E203400 | unit << 22,
            LessUnsigned => 0x6E203400 | unit << 22,
            FloatEqual => isDouble ? 0x4E60E400 : 0x4E20E400,
            FloatLess => isDouble ? 0x6EE0E400 : 0x6EA0E400,
            FloatAtMost => isDouble ? 0x6E60E400 : 0x6E20E400,
            Minimum => 0x4E206C00 | unit << 22,
            Maximum => 0x4E206400 | unit << 22,
            MinimumUnsigned => 0x6E206C00 | unit << 22,
            MaximumUnsigned => 0x6E206400 | unit << 22,
        };
        // These instructions only know "greater".
        const isSwapped = [LaneWork.Less, LaneWork.LessUnsigned, LaneWork.FloatLess, LaneWork.FloatAtMost].contains(&work);
        const (first, second) = isSwapped ? (right, left) : (left, right);
        self.emit(word | second << 16 | first << 5 | to);
    }

    function shiftLanes(self: &mut Arm64, to: u32, from: u32, count: u32, size: usize, isLeft: bool, isSigned: bool): void {
        let distance = count;
        if (!isLeft) {
            distance = 17;
            self.emit(0x4B0003E0 | count << 16 | distance);
        }
        self.spread(16, distance, size, false);
        self.emit((isSigned ? 0x4E204400 as u32 : 0x6E204400) | size.trailingZeros() as u32 << 22 | 16 << 16 | from << 5 | to);
    }

    function spread(self: &mut Arm64, to: u32, from: u32, size: usize, isFloat: bool): void {
        self.emit((isFloat ? 0x4E000400 as u32 : 0x4E000C00) | size as u32 << 16 | from << 5 | to);
    }

    function joinLanes(self: &mut Arm64, to: u32, first: u32, second: u32, size: usize): void {
        self.emit((size == 8 ? 0x4EC03800 as u32 : 0x4E803800) | second << 16 | first << 5 | to);
    }

    function takeLane(self: &mut Arm64, to: u32, from: u32, place: u32, size: usize): void {
        if (place == 0) { self.moveFloat(to, from); return; }
        self.emit((size == 8 ? 0x5E180400 as u32 : 0x5E0C0400) | from << 5 | to);
    }

    function chooseLanes(self: &mut Arm64, to: u32, mask: u32, yes: u32, no: u32): void {
        // Three instructions do this, for each register that the result can take.
        if (to == no) { self.emit(0x6EA01C00 | mask << 16 | yes << 5 | to); return; }
        if (to == yes) { self.emit(0x6EE01C00 | mask << 16 | no << 5 | to); return; }
        if (to != mask) { self.emit(0x4EA01C00 | mask << 16 | mask << 5 | to); }
        self.emit(0x6E601C00 | no << 16 | yes << 5 | to);
    }

    function anyLane(self: &mut Arm64, to: u32, from: u32): void {
        // The largest of four numbers
        self.emit(0x6EB0A800 | from << 5 | 16);
        self.floatToBits(to, 16, true);
    }

    function canShiftLanes(self: &Arm64, _: usize, _: bool): bool { return true; }

    function sumPairs(self: &mut Arm64, to: u32, from: u32, size: usize, wanted: usize, isSigned: bool): void {
        let (own, source) = (size, from);
        while (own < wanted) {
            self.emit((isSigned ? 0x4E202800 as u32 : 0x6E202800) | own.trailingZeros() as u32 << 22 | source << 5 | to);
            source = to;
            own *= 2;
        }
    }

    function canSumPairs(self: &Arm64, _: usize, _: bool): bool { return true; }

    function sumLanes(self: &mut Arm64, to: u32, from: u32, size: usize, work: LaneWork): void {
        if (work == LaneWork.FloatAdd) { self.emit((size == 8 ? 0x7E70D800 as u32 : 0x7E30D800) | from << 5 | to); return; }
        if (work != LaneWork.Add) {
            const code: u32 = match (work) { Minimum => 0x4E31A800, Maximum => 0x4E30A800, MinimumUnsigned => 0x6E31A800, _ => 0x6E30A800 };
            self.emit(code | size.trailingZeros() as u32 << 22 | from << 5 | 16);
            self.floatToBits(to, 16, true);
            if (size < 4 && (work == LaneWork.Minimum || work == LaneWork.Maximum)) { self.extend(to, to, size, true); }
            return;
        }
        // The first one adds four numbers, and the other one two.
        self.emit((size == 4 ? 0x4EB1B800 as u32 : 0x5EF1B800) | from << 5 | 16);
        self.floatToBits(to, 16, size == 4);
    }

    function needsHalves(self: &Arm64): bool { return false; }

    function alignStack(self: &mut Arm64): void {}
}

// Whether a sum can have a number in its instruction.
function isSum(value: u64): bool { return value < 4096 || (value & 4095) == 0 && value < 4096 * 4096; }

function negative(value: u64, isLong: bool): u64 {
    const own = (0 as u64).wrappingSub(value);
    return isLong ? own : own & 0xFFFFFFFF;
}

// A number that repeats a run of ones, in the form of the instructions for
// bits. Zero and the number with all bits have none.
function bitmask(given: u64, isLong: bool): u32 | null {
    let value = given;
    if (!isLong) { value = value & 0xFFFFFFFF; value |= value << 32; }
    if (value == 0 || value == 0xFFFFFFFFFFFFFFFF) { return null; }
    // The shortest part that repeats
    let size: u64 = 64;
    while (size > 2) {
        const half = size / 2;
        const part = (1 as u64 << half) - 1;
        if ((value & part) != (value >> half & part)) { break; }
        size = half;
    }
    const all = 0xFFFFFFFFFFFFFFFF as u64 >> (64 - size);
    const unit = value & all;
    const ones = unit.countOnes() as u64;
    // Turn it until the ones are at the bottom.
    for (const turn of 0..size) {
        const turned = turn == 0 ? unit : (unit >> turn | unit << (size - turn)) & all;
        if (turned != (1 as u64 << ones) - 1) { continue; }
        const rotation = (size - turn) % size;
        const length = ~(size * 2 - 1) & 0x3F | ones - 1;
        return Some((size == 64 ? 1 << 12 as u32 : 0) | rotation as u32 << 6 | length as u32);
    }
    return null;
}

// The eight bits for a float with few digits.
function shortFloat(bits: u64, isSingle: bool): u32 | null {
    const (fraction, width) = (isSingle ? 23 as u64 : 52, isSingle ? 8 as u64 : 11);
    const lower = fraction - 4;
    if ((bits & (1 as u64 << lower) - 1) != 0) { return null; }
    const exponent = bits >> fraction & (1 as u64 << width) - 1;
    // The exponent starts with a bit, which the next ones invert, and repeat.
    const top = exponent >> (width - 1);
    const middle = exponent >> 2 & (1 as u64 << (width - 3)) - 1;
    if (middle != (top == 1 ? 0 : (1 as u64 << (width - 3)) - 1)) { return null; }
    const sign = bits >> (fraction + width) & 1;
    return Some((sign << 7 | (top ^ 1) << 6 | (exponent & 3) << 4 | bits >> lower & 15) as u32);
}

// Conditions have the numbers of the processor.
function codeOf(condition: Condition): u32 { return condition as u32; }

function sizeBits(size: usize): u32 {
    return match (size) { 1 => 0, 2 => 0x40000000, 4 => 0x80000000, _ => 0xC0000000 };
}

function extension(size: usize, isSigned: bool): u32 {
    const plain: u32 = match (size) { 1 => 0, 2 => 1, 4 => 2, _ => 3 };
    return isSigned ? plain + 4 : plain;
}
