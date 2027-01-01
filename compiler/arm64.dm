// Writes instructions of 64-bit ARM processors.
//
// The registers 14 to 17 and the vector registers 16 and 17 belong to this
// file. Addresses that callers pass never use them as a base.
import { truncate } from "std/core/intrinsics";

// Reads as zero and ignores writes, or means the stack pointer, depending on
// the instruction.
export const ZERO: u32 = 31;
export const STACK: u32 = 31;
export const FRAME: u32 = 29;

// The order matches the encoding, and neighbors are opposites.
export enum Condition {
    Equal, NotEqual, AboveEqual, Below, Negative, Positive, Overflow, NoOverflow,
    Above, BelowEqual, GreaterEqual, Less, Greater, LessEqual,
}

export function opposite(condition: Condition): Condition {
    return match (condition) {
        Equal => Condition.NotEqual,
        NotEqual => Condition.Equal,
        AboveEqual => Condition.Below,
        Below => Condition.AboveEqual,
        Negative => Condition.Positive,
        Positive => Condition.Negative,
        Overflow => Condition.NoOverflow,
        NoOverflow => Condition.Overflow,
        Above => Condition.BelowEqual,
        BelowEqual => Condition.Above,
        GreaterEqual => Condition.Less,
        Less => Condition.GreaterEqual,
        Greater => Condition.LessEqual,
        LessEqual => Condition.Greater,
    };
}

// Instructions that compute a register from two others.
export const ADD: u32 = 0x8B000000;
export const ADD_FLAGS: u32 = 0xAB000000;
export const ADD_CARRY: u32 = 0x9A000000;
export const ADD_CARRY_FLAGS: u32 = 0xBA000000;
export const SUBTRACT: u32 = 0xCB000000;
export const SUBTRACT_FLAGS: u32 = 0xEB000000;
export const SUBTRACT_CARRY: u32 = 0xDA000000;
export const SUBTRACT_CARRY_FLAGS: u32 = 0xFA000000;
export const AND: u32 = 0x8A000000;
export const OR: u32 = 0xAA000000;
export const OR_NOT: u32 = 0xAA200000;
export const XOR: u32 = 0xCA000000;
export const MULTIPLY: u32 = 0x9B007C00;
export const MULTIPLY_HIGH: u32 = 0x9B407C00;
export const MULTIPLY_HIGH_UNSIGNED: u32 = 0x9BC07C00;
export const DIVIDE: u32 = 0x9AC00C00;
export const DIVIDE_UNSIGNED: u32 = 0x9AC00800;
export const SHIFT_LEFT: u32 = 0x9AC02000;
export const SHIFT_RIGHT_UNSIGNED: u32 = 0x9AC02400;
export const SHIFT_RIGHT: u32 = 0x9AC02800;
// The same for floats with 64 bits.
export const FLOAT_ADD: u32 = 0x1E602800;
export const FLOAT_SUBTRACT: u32 = 0x1E603800;
export const FLOAT_MULTIPLY: u32 = 0x1E600800;
export const FLOAT_DIVIDE: u32 = 0x1E601800;
// Instructions that compute a register from another one.
export const LEADING_ZEROS: u32 = 0xDAC01000;
export const REVERSE_BITS: u32 = 0xDAC00000;
export const FLOAT_MOVE: u32 = 0x1E604000;
export const FLOAT_NEGATE: u32 = 0x1E614000;
export const FLOAT_WIDEN: u32 = 0x1E22C000;
export const FLOAT_NARROW: u32 = 0x1E624000;
export const FLOAT_FROM_SIGNED: u32 = 0x9E620000;
export const FLOAT_FROM_UNSIGNED: u32 = 0x9E630000;
export const FLOAT_TO_SIGNED: u32 = 0x9E780000;
export const FLOAT_TO_UNSIGNED: u32 = 0x9E790000;
export const FLOAT_FROM_BITS: u32 = 0x9E670000;
export const FLOAT_TO_BITS: u32 = 0x9E660000;
export const FLOAT_FROM_BITS_32: u32 = 0x1E270000;
export const FLOAT_TO_BITS_32: u32 = 0x1E260000;
// Turns an instruction for floats with 64 bits into the one for 32 bits.
export const SINGLE: u32 = 0x00400000;

// A place in memory.
export struct Address {
    base: u32;
    offset: i64;

    function plus(self: Address, distance: usize): Address {
        return Address { base: self.base, offset: self.offset + distance as i64 };
    }
}

export function inStack(offset: usize): Address {
    return Address { base: STACK, offset: offset as i64 };
}

export function at(base: u32): Address {
    return Address { base: base, offset: 0 };
}

const NOWHERE: u32 = 0xFFFFFFFF;

// A jump whose distance is known at the end of the function.
struct Jump {
    at: u32;
    label: u32;
}

export struct Arm64 {
    code: Vector<u32>;
    // Where the labels of the current function are.
    private labels: Vector<u32>;
    private jumps: Vector<Jump>;
    // A jump was longer than its instruction allows.
    tooFar: bool;

    function new(): Arm64 {
        return Arm64 { code: Vector.new(), labels: Vector.new(), jumps: Vector.new(), tooFar: false };
    }

    function emit(self: &mut Arm64, word: u32): void {
        self.code.push(word);
    }

    // Labels

    function label(self: &mut Arm64): u32 {
        self.labels.push(NOWHERE);
        return self.labels.length as u32 - 1;
    }

    function place(self: &mut Arm64, label: u32): void {
        self.labels[label] = self.code.length as u32;
    }

    private function jumpTo(self: &mut Arm64, word: u32, label: u32): void {
        self.jumps.push(Jump { at: self.code.length as u32, label: label });
        self.emit(word);
    }

    function jump(self: &mut Arm64, label: u32): void { self.jumpTo(0x14000000, label); }

    function jumpIf(self: &mut Arm64, condition: Condition, label: u32): void {
        self.jumpTo(0x54000000 | condition as u32, label);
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

    function compute(self: &mut Arm64, operation: u32, to: u32, left: u32, right: u32): void {
        self.emit(operation | right << 16 | left << 5 | to);
    }

    // Like `compute` with the right register shifted to the left.
    function computeShifted(self: &mut Arm64, operation: u32, to: u32, left: u32, right: u32, shift: u32): void {
        self.emit(operation | right << 16 | shift << 10 | left << 5 | to);
    }

    function convert(self: &mut Arm64, operation: u32, to: u32, from: u32): void {
        self.emit(operation | from << 5 | to);
    }

    // to = left * right + added
    function multiplyAdd(self: &mut Arm64, to: u32, left: u32, right: u32, added: u32): void {
        self.emit(0x9B000000 | right << 16 | added << 10 | left << 5 | to);
    }

    // to = from - left * right
    function multiplySubtract(self: &mut Arm64, to: u32, left: u32, right: u32, from: u32): void {
        self.emit(0x9B008000 | right << 16 | from << 10 | left << 5 | to);
    }

    function compare(self: &mut Arm64, left: u32, right: u32): void {
        self.compute(SUBTRACT_FLAGS, ZERO, left, right);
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

    // Compare with the negative of a small constant.
    function compareNegative(self: &mut Arm64, left: u32, value: u32): void {
        self.emit(0xB1000000 | value << 10 | left << 5 | ZERO);
    }

    // When the condition holds, compare again, and otherwise act as if the
    // values had been different.
    function compareAlso(self: &mut Arm64, condition: Condition, left: u32, right: u32): void {
        self.emit(0xFA400000 | right << 16 | condition as u32 << 12 | left << 5);
    }

    function compareFloats(self: &mut Arm64, left: u32, right: u32, isSingle: bool): void {
        self.emit((isSingle ? 0x1E202000 as u32 : 0x1E602000) | right << 16 | left << 5);
    }

    // Compare a register with itself reduced to an integer of a few bytes.
    function compareReduced(self: &mut Arm64, register: u32, size: usize, isSigned: bool): void {
        self.emit(0xEB200000 | register << 16 | extension(size, isSigned) << 13 | register << 5 | ZERO);
    }

    function set(self: &mut Arm64, to: u32, condition: Condition): void {
        self.emit(0x9A9F07E0 | opposite(condition) as u32 << 12 | to);
    }

    function select(self: &mut Arm64, to: u32, condition: Condition, yes: u32, no: u32): void {
        self.emit(0x9A800000 | no << 16 | condition as u32 << 12 | yes << 5 | to);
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

    function shiftLeft(self: &mut Arm64, to: u32, from: u32, count: u32): void {
        if (count == 0) { self.move(to, from); return; }
        self.emit(0xD3400000 | (64 - count) << 16 | (63 - count) << 10 | from << 5 | to);
    }

    function flip(self: &mut Arm64, to: u32, from: u32): void { self.emit(0xD2400000 | from << 5 | to); }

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
            self.emit(word | (distance / unit) as u32 << 10 | rest);
        } else if (distance >= -256 && distance < 256) {
            self.emit(word ^ 0x01000000 | (truncate<u32, i64>(distance) & 0x1FF) << 12 | rest);
        } else {
            self.constant(17, truncate<u64, i64>(distance));
            self.emit(word ^ 0x01000000 | 0x00206800 | 17 << 16 | rest);
        }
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

    // Load or store two registers. The offset is a multiple of eight below 512.
    function pair(self: &mut Arm64, isLoad: bool, isFloat: bool, first: u32, second: u32, place: Address): void {
        const word: u32 = (isFloat ? 0x6D000000 : 0xA9000000) | (isLoad ? 0x00400000 : 0);
        self.emit(word | (truncate<u32, i64>(place.offset / 8) & 0x7F) << 15 | second << 10 | place.base << 5 | first);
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
            self.emit(0x54000000 | (0x80000 - 3) << 5 | Condition.NotEqual as u32);
            self.copy(at(15), at(14), size % 32);
            return;
        }
        for (const (start, part) of pieces(size).intoIterator()) {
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
            self.emit(0x54000000 | (0x80000 - 2) << 5 | Condition.NotEqual as u32);
            self.clear(at(15), size % 32);
            return;
        }
        for (const (start, part) of pieces(size).intoIterator()) {
            if (part == 16) { self.storeFloat(16, to.plus(start), 16); } else { self.store(ZERO, to.plus(start), part); }
        }
    }

    // Atomic operations. The address is in a register.

    function loadOrdered(self: &mut Arm64, to: u32, from: u32, size: usize): void {
        self.emit(0x08DFFC00 | sizeBits(size) | from << 5 | to);
    }

    function storeOrdered(self: &mut Arm64, from: u32, to: u32, size: usize): void {
        self.emit(0x089FFC00 | sizeBits(size) | to << 5 | from);
    }

    // Load a value and watch its place until `storeReserved`.
    function loadReserved(self: &mut Arm64, to: u32, from: u32, size: usize): void {
        self.emit(0x085FFC00 | sizeBits(size) | from << 5 | to);
    }

    // `failed` becomes zero unless something else wrote to the place.
    function storeReserved(self: &mut Arm64, failed: u32, from: u32, to: u32, size: usize): void {
        self.emit(0x0800FC00 | sizeBits(size) | failed << 16 | to << 5 | from);
    }

    function fence(self: &mut Arm64): void { self.emit(0xD5033BBF); }

    // Count the bits that are set, through a vector register.
    function countOnes(self: &mut Arm64, to: u32, from: u32): void {
        self.emit(FLOAT_FROM_BITS | from << 5 | 16);
        self.emit(0x0E205800 | 16 << 5 | 16);
        self.emit(0x0E31B800 | 16 << 5 | 16);
        self.emit(FLOAT_TO_BITS | 16 << 5 | to);
    }
}

function sizeBits(size: usize): u32 {
    return match (size) { 1 => 0, 2 => 0x40000000, 4 => 0x80000000, _ => 0xC0000000 };
}

function extension(size: usize, isSigned: bool): u32 {
    const plain: u32 = match (size) { 1 => 0, 2 => 1, 4 => 2, _ => 3 };
    return isSigned ? plain + 4 : plain;
}

// Divide a number of bytes into accesses. The last ones can overlap.
function pieces(size: usize): Vector<(usize, usize)> {
    let out = Vector<(usize, usize)>.new();
    let start: usize = 0;
    for (const part of [16, 8, 4, 2, 1] as [usize; 5]) {
        while (size - start >= part) {
            out.push((start, part));
            start += part;
        }
        if (start < size && size > part) {
            out.push((size - part, part));
            return out;
        }
    }
    return out;
}
