// Writes instructions of x86-64 processors.
//
// The code generator uses the register numbers of ARM. `GENERAL_*` translate
// them. Registers 16 and 17 both stand for r11, which belongs to this file
// like one vector register, except that callers may put a function or an index
// there for the next instruction.
import {
    Address, at, Atomic, Bank, BitCount, Changes, Condition, FloatChange, FloatOperation, Indexed, LaneWork, Machine, NO_CHANGES, Operation, opposite, pieces, Roles,
    Second, Work, ZERO, Shift,
} from "./machine.dm";
import { truncate } from "std/core/intrinsics";

// Which registers hold arguments, and which ones a function has to preserve.
export enum Abi { SystemV, Windows }

const RAX: u8 = 0;
const RCX: u8 = 1;
const RDX: u8 = 2;
const RBX: u8 = 3;
const RSP: u8 = 4;
const RBP: u8 = 5;
const RSI: u8 = 6;
const RDI: u8 = 7;
const R8: u8 = 8;
const R9: u8 = 9;
const R10: u8 = 10;
const R11: u8 = 11;
const R12: u8 = 12;
const R13: u8 = 13;
const R14: u8 = 14;
const R15: u8 = 15;
const NEVER: u8 = 255;

// Registers that do not preserve their value come first: arguments 0 to 5,
// then 8 to 13 for work, and 16 and 17. Those from 19 on hold locals. 26 and
// 27 are results.
const GENERAL_SYSTEM_V: [u8; 32] = [
    RDI, RSI, RDX, RCX, R8, R9, NEVER, NEVER, R9, RAX, RCX, R8, RDX, R10, NEVER, NEVER,
    R11, R11, NEVER, RBX, R12, R13, R14, R15, NEVER, NEVER, RAX, RDX, NEVER, RBP, NEVER, RSP,
];
const GENERAL_WINDOWS: [u8; 32] = [
    RCX, RDX, R8, R9, NEVER, NEVER, NEVER, NEVER, R9, RAX, RCX, R8, RDX, R10, NEVER, NEVER,
    R11, R11, NEVER, RBX, R12, R13, R14, R15, RSI, RDI, RAX, RDX, NEVER, RBP, NEVER, RSP,
];
const SCRATCH: u32 = 16;

const NOWHERE: u32 = 0xFFFFFFFF;

struct Jump {
    // Where the four bytes with the distance are.
    at: u32;
    label: u32;
}

// The number that stands for the register with results.
export const RESULT: u32 = 26;

export struct X64 implements Machine {
    private code: Vector<u8>;
    private abi: Abi;
    private general: [u8; 32];
    private labels: Vector<u32>;
    private jumps: Vector<Jump>;

    function new(abi: Abi): X64 {
        return X64 {
            code: Vector.new(), abi: abi, general: abi == Abi.Windows ? GENERAL_WINDOWS : GENERAL_SYSTEM_V, labels: Vector.new(), jumps: Vector.new(),
        };
    }

    function roles(self: &X64): Roles {
        return Roles { isX64: true, result: RESULT, indirect: 0, saved: self.abi == Abi.Windows ? 7 : 5, savedVectors: 0, lastSpare: 16 };
    }

    function position(self: &X64): usize { return self.code.length; }

    function bytes(self: &X64): Vector<u8> { return self.code.clone(); }

    function isTooFar(self: &X64): bool { return self.code.length > 0x7FFFFFFF; }

    // Encoding

    private function byte(self: &mut X64, value: u32): void { self.code.push(value as u8); }

    private function word(self: &mut X64, value: u32): void {
        for (const n of 0..4 as u32) { self.code.push((value >> (n * 8) & 255) as u8); }
    }

    private function patch(self: &mut X64, position: usize, value: u32): void {
        for (const n of 0..4 as usize) { self.code[position + n] = (value >> (n * 8) as u32 & 255) as u8; }
    }

    private function real(self: &X64, register: u32): u32 { return self.general[register] as u32; }

    private function float(self: &X64, register: u32): u32 {
        const isWindows = self.abi == Abi.Windows;
        return match (register) { 16 | 17 => isWindows ? 3 : 15, 18 => isWindows ? 4 : 8, 19 => isWindows ? 5 : 9, _ => register };
    }

    // The bytes before and the number of an instruction. Numbers above 255
    // start with 0x0F, and a prefix can be in the third byte.
    private function opcode(self: &mut X64, code: u32, isWide: bool, register: u32, index: u32, base: u32, isByte: bool): void {
        if (code >> 16 != 0) { self.byte(code >> 16); }
        const rex = (isWide ? 8 as u32 : 0) | (register >> 3) << 2 | (index >> 3) << 1 | base >> 3;
        // Without this prefix, some numbers mean the second byte of a register.
        if (rex != 0 || isByte) { self.byte(0x40 | rex); }
        if ((code >> 8 & 255) != 0) { self.byte(code >> 8 & 255); }
        self.byte(code & 255);
    }

    // An instruction with two registers of the processor.
    private function pair(self: &mut X64, code: u32, register: u32, other: u32, isWide: bool): void {
        self.opcode(code, isWide, register, 0, other, false);
        self.byte(0xC0 | (register & 7) << 3 | other & 7);
    }

    private function bytePair(self: &mut X64, code: u32, register: u32, other: u32): void {
        self.opcode(code, false, register, 0, other, true);
        self.byte(0xC0 | (register & 7) << 3 | other & 7);
    }

    // An instruction with a register and a place in memory.
    private function memory(self: &mut X64, code: u32, register: u32, place: Address, isWide: bool, isByte: bool): void {
        const base = self.real(place.base);
        self.opcode(code, isWide, register, 0, base, isByte);
        self.place8(register, base, place.offset);
    }

    private function place8(self: &mut X64, register: u32, base: u32, offset: i64): void {
        const isSmall = offset >= -128 && offset < 128;
        const isNone = offset == 0 && (base & 7) != 5;
        self.byte((isNone ? 0 as u32 : isSmall ? 0x40 : 0x80) | (register & 7) << 3 | base & 7);
        if ((base & 7) == 4) { self.byte(0x24); }
        if (isNone) { return; }
        if (isSmall) { self.byte(truncate<u32, i64>(offset) & 255); } else { self.word(truncate<u32, i64>(offset)); }
    }

    // The same with an index: base + index * 2^scale + offset.
    private function indexed(self: &mut X64, code: u32, register: u32, base: u32, index: u32, scale: u32, offset: i64, isWide: bool): void {
        self.opcode(code, isWide, register, index, base, false);
        self.byte(0x84 | (register & 7) << 3);
        self.byte(scale << 6 | (index & 7) << 3 | base & 7);
        self.word(truncate<u32, i64>(offset));
    }

    // A register that holds the value, also for zero.
    private function source(self: &mut X64, register: u32): u32 {
        if (register != ZERO) { return self.real(register); }
        self.zero(R11 as u32);
        return R11 as u32;
    }

    // This keeps the flags, as opposed to a shorter instruction.
    private function zero(self: &mut X64, real: u32): void {
        self.opcode(0xB8 | real & 7, false, 0, 0, real, false);
        self.word(0);
    }

    // Use a constant with an instruction of the group 0x81.
    private function withConstant(self: &mut X64, group: u32, real: u32, value: u32, isWide: bool): void {
        const signed = truncate<i32, u32>(value);
        const isSmall = signed >= -128 && signed < 128;
        self.opcode(isSmall ? 0x83 : 0x81, isWide, group, 0, real, false);
        self.byte(0xC0 | group << 3 | real & 7);
        if (isSmall) { self.byte(value & 255); } else { self.word(value); }
    }

    // Functions

    function debugNumber(self: &X64, register: u32): u32 {
        if (register >= 32) { return register - 32 + 17; }
        const numbers: [u8; 8] = [0, 2, 1, 3, 7, 6, 4, 5];
        const real = self.general[register];
        return (real < 8 ? numbers[real] : real) as u32;
    }

    function enter(self: &mut X64): usize {
        self.byte(0x55);
        self.pair(0x89, RSP as u32, RBP as u32, true);
        // This does nothing until the size is known.
        for (const _ of 0..10) { self.byte(0x90); }
        return self.code.length - 10;
    }

    function reserve(self: &mut X64, position: usize, size: usize): usize | null {
        if (size == 0) { return null; }
        if (size < 4096) {
            // sub rsp, size, and one long instruction that does nothing
            for (const (n, value) of [0x48 as u8, 0x81, 0xEC].iterate().enumerate()) { self.code[position + n] = *value; }
            self.patch(position + 3, size as u32);
            for (const (n, value) of [0x0F as u8, 0x1F, 0x00].iterate().enumerate()) { self.code[position + 7 + n] = *value; }
            return null;
        }
        // mov eax, size and a call
        self.code[position] = 0xB8;
        self.patch(position + 1, size as u32);
        self.code[position + 5] = 0xE8;
        self.patch(position + 6, 0);
        return position + 6;
    }

    function leave(self: &mut X64): void {
        self.byte(0xC9);
        self.byte(0xC3);
    }

    function enterSmall(self: &mut X64): void {
        self.byte(0x55);
        self.pair(0x89, RSP as u32, RBP as u32, true);
        self.byte(0x50 | RBX as u32);
        self.byte(0x41);
        self.byte(0x54);
        // Functions of Windows store arguments above their return address.
        if (self.abi == Abi.Windows) { self.withConstant(5, RSP as u32, 32, true); }
    }

    function leaveSmall(self: &mut X64): void {
        if (self.abi == Abi.Windows) { self.withConstant(0, RSP as u32, 32, true); }
        self.byte(0x41);
        self.byte(0x5C);
        self.byte(0x58 | RBX as u32);
        self.byte(0x5D);
        self.byte(0xC3);
    }

    // The size is in rax. Arguments stay where they are.
    function probe(self: &mut X64): void {
        // Take the address of the caller, which goes below the new space.
        self.byte(0x41);
        self.byte(0x5B);
        const (again, end) = (self.label(), self.label());
        self.place(again);
        self.withConstant(7, RAX as u32, 4096, true);
        self.jumpIf(Condition.Below, end);
        self.withConstant(5, RSP as u32, 4096, true);
        self.touch();
        self.withConstant(5, RAX as u32, 4096, true);
        self.jump(again);
        self.place(end);
        self.pair(0x29, RAX as u32, RSP as u32, true);
        self.touch();
        self.pair(0xFF, 4, R11 as u32, false);
    }

    // or qword [rsp], 0
    private function touch(self: &mut X64): void { for (const value of [0x48 as u32, 0x83, 0x0C, 0x24, 0]) { self.byte(*value); } }

    function stop(self: &mut X64): void {
        self.byte(0x0F);
        self.byte(0x0B);
    }

    function call(self: &mut X64, register: u32): void { self.pair(0xFF, 2, self.real(register), false); }

    // What is filled in later. Distances count from the end of their bytes.

    private function later(self: &mut X64): usize {
        self.word(0);
        return self.code.length - 4;
    }

    function callLater(self: &mut X64): usize {
        self.byte(0xE8);
        return self.later();
    }

    function addressLater(self: &mut X64, to: u32, isLoaded: bool): usize {
        const real = self.real(to);
        self.opcode(isLoaded ? 0x8B : 0x8D, true, real, 0, 0, false);
        self.byte((real & 7) << 3 | 5);
        return self.later();
    }

    function textLater(self: &mut X64, to: u32): usize { return self.addressLater(to, false); }

    function fillText(self: &mut X64, position: usize, target: usize): void { self.patch(position, (target - position - 4) as u32); }

    // Labels

    function label(self: &mut X64): u32 {
        self.labels.push(NOWHERE);
        return self.labels.length as u32 - 1;
    }

    function place(self: &mut X64, label: u32): void { self.labels[label] = self.code.length as u32; }

    private function jumpTo(self: &mut X64, label: u32): void {
        const position = self.later();
        self.jumps.push(Jump { at: position as u32, label: label });
    }

    function jump(self: &mut X64, label: u32): void {
        self.byte(0xE9);
        self.jumpTo(label);
    }

    function jumpIf(self: &mut X64, condition: Condition, label: u32): void {
        self.byte(0x0F);
        self.byte(0x80 | codeOf(condition));
        self.jumpTo(label);
    }

    function jumpIfZero(self: &mut X64, register: u32, label: u32): void {
        if (register == ZERO) { self.jump(label); return; }
        self.compare(register, ZERO);
        self.jumpIf(Condition.Equal, label);
    }

    function jumpIfNotZero(self: &mut X64, register: u32, label: u32): void {
        if (register == ZERO) { return; }
        self.compare(register, ZERO);
        self.jumpIf(Condition.NotEqual, label);
    }

    function finish(self: &mut X64): void {
        for (const n of 0..self.jumps.length) {
            const (position, label) = (self.jumps[n].at, self.jumps[n].label);
            const distance = self.labels[label] as i64 - position as i64 - 4;
            self.patch(position as usize, truncate<u32, i64>(distance));
        }
        self.jumps.clear();
        self.labels.clear();
    }

    // Registers

    private function moveReal(self: &mut X64, to: u32, from: u32): void { if (to != from) { self.pair(0x89, from, to, true); } }

    function move(self: &mut X64, to: u32, from: u32): void {
        if (from == ZERO) { self.zero(self.real(to)); } else { self.moveReal(self.real(to), self.real(from)); }
    }

    function constant(self: &mut X64, to: u32, value: u64): void {
        const real = self.real(to);
        if (value <= 0xFFFFFFFF) {
            self.opcode(0xB8 | real & 7, false, 0, 0, real, false);
            self.word(value as u32);
            return;
        }
        if (value >= 0xFFFFFFFF80000000) {
            self.opcode(0xC7, true, 0, 0, real, false);
            self.byte(0xC0 | real & 7);
            self.word((value & 0xFFFFFFFF) as u32);
            return;
        }
        self.opcode(0xB8 | real & 7, true, 0, 0, real, false);
        self.word((value & 0xFFFFFFFF) as u32);
        self.word((value >> 32) as u32);
    }

    // Instructions change their first operand, so the left side has to be
    // there, and the right side elsewhere. Returns the right one.
    private function arrange(self: &mut X64, to: u32, left: u32, right: u32, canSwap: bool): u32 {
        if (to == right && to != left) {
            if (canSwap) { return left; }
            self.moveReal(R11 as u32, right);
            self.moveReal(to, left);
            return R11 as u32;
        }
        self.moveReal(to, left);
        return right;
    }

    function compute(self: &mut X64, operation: Operation, to: u32, left: u32, right: u32): void {
        const target = self.real(to);
        match (operation) {
            Multiply => {
                const (first, second) = (self.source(left), self.source(right));
                const other = self.arrange(target, first, second, true);
                self.pair(0x0FAF, target, other, true);
            },
            MultiplyHigh => {
                self.multiplyWide(left, right);
                self.moveReal(target, RDX as u32);
            },
            ShiftLeft | ShiftRight | ShiftRightUnsigned => {
                // The distance has to be in rcx.
                const (first, distance) = (self.source(left), self.source(right));
                self.moveReal(RCX as u32, distance);
                self.moveReal(target, first);
                self.pair(0xD3, match (operation) { ShiftLeft => 4, ShiftRight => 7, _ => 5 }, target, true);
            },
            _ => { self.simple(operation, target, left, right, true, 8); },
        }
    }

    // Add, subtract, and operations on bits, with an operand size.
    private function simple(self: &mut X64, operation: Operation, target: u32, left: u32, right: u32, canSwap: bool, size: usize): void {
        if (operation == Operation.Subtract && left == ZERO) {
            self.moveReal(target, self.source(right));
            self.sized(0xF7, 3, target, size);
            return;
        }
        const (first, second) = (self.source(left), self.source(right));
        const other = self.arrange(target, first, second, canSwap && operation != Operation.Subtract);
        const code: u32 = match (operation) { Add => 0x01, Subtract => 0x29, And => 0x21, Or => 0x09, _ => 0x31 };
        self.sized(code, other, target, size);
    }

    // The number for bytes is always one below.
    private function sized(self: &mut X64, code: u32, register: u32, other: u32, size: usize): void {
        if (size == 1) { self.bytePair(code - 1, register, other); return; }
        if (size == 2) { self.byte(0x66); }
        self.pair(code, register, other, size == 8);
    }

    // Leaves the product in rdx and rax.
    private function multiplyWide(self: &mut X64, left: u32, right: u32): void {
        const (first, second) = (self.source(left), self.source(right));
        // Either side can be in rax already.
        const other = second == RAX as u32 ? first : second;
        self.moveReal(RAX as u32, second == RAX as u32 ? second : first);
        self.pair(0xF7, 4, other, true);
    }

    function invert(self: &mut X64, to: u32, from: u32): void {
        self.move(to, from);
        self.pair(0xF7, 2, self.real(to), true);
    }

    function checked(self: &mut X64, operation: Operation, to: u32, left: u32, right: u32, size: usize, isSigned: bool): Condition {
        const target = self.real(to);
        if (operation == Operation.Multiply) {
            if (size == 8 && !isSigned) {
                self.multiplyWide(left, right);
                self.moveReal(target, RAX as u32);
                return Condition.Below;
            }
            if (size == 1 || !isSigned) {
                // The exact result fits into 64 bits.
                self.compute(operation, to, left, right);
                self.compareReduced(to, size, isSigned);
                return Condition.NotEqual;
            }
            const (first, second) = (self.source(left), self.source(right));
            const other = self.arrange(target, first, second, true);
            if (size == 2) { self.byte(0x66); }
            self.pair(0x0FAF, target, other, size == 8);
        } else {
            self.simple(operation, target, left, right, true, size);
        }
        // This keeps the flags.
        if (size < 8) { self.extend(to, to, size, isSigned); }
        return isSigned ? Condition.Overflow : Condition.Below;
    }

    // Leaves the quotient in rax and the rest in rdx.
    private function divideReal(self: &mut X64, left: u32, right: u32, isSigned: bool): void {
        let divisor = self.source(right);
        if (divisor == RAX as u32 || divisor == RDX as u32) {
            self.moveReal(R11 as u32, divisor);
            divisor = R11 as u32;
        }
        if (left == ZERO) { self.zero(RAX as u32); } else { self.moveReal(RAX as u32, self.real(left)); }
        if (isSigned) {
            self.byte(0x48);
            self.byte(0x99);
        } else {
            self.zero(RDX as u32);
        }
        self.pair(0xF7, isSigned ? 7 : 6, divisor, true);
    }

    function divide(self: &mut X64, to: u32, left: u32, right: u32, isSigned: bool): void {
        self.divideReal(left, right, isSigned);
        self.moveReal(self.real(to), RAX as u32);
    }

    function remainder(self: &mut X64, to: u32, left: u32, right: u32, isSigned: bool): void {
        const end = self.label();
        if (isSigned) {
            // Dividing the smallest number by -1 would stop the program, and the
            // rest is always zero.
            const fine = self.label();
            self.compareConstant(right, 0xFFFFFFFFFFFFFFFF);
            self.jumpIf(Condition.NotEqual, fine);
            self.zero(RDX as u32);
            self.jump(end);
            self.place(fine);
        }
        self.divideReal(left, right, isSigned);
        self.place(end);
        self.moveReal(self.real(to), RDX as u32);
    }

    function addScaled(self: &mut X64, to: u32, base: u32, index: u32, size: usize): void {
        if (index == ZERO || size == 0) { self.move(to, base); return; }
        const (target, step) = (self.real(to), self.real(index));
        if (base == ZERO) { self.multiplyReal(target, step, size); return; }
        const start = self.real(base);
        if (size == 1 || size == 2 || size == 4 || size == 8) {
            self.indexed(0x8D, target, start, step, (size as u64).trailingZeros() as u32, 0, true);
            return;
        }
        self.multiplyReal(R11 as u32, step, size);
        self.indexed(0x8D, target, start, R11 as u32, 0, 0, true);
    }

    private function multiplyReal(self: &mut X64, to: u32, from: u32, size: usize): void {
        self.pair(0x69, to, from, true);
        self.word(size as u32);
    }

    function decrement(self: &mut X64, register: u32): void { self.withConstant(5, self.real(register), 1, true); }

    function compare(self: &mut X64, left: u32, right: u32): void {
        const first = self.source(left);
        if (right == ZERO) { self.pair(0x85, first, first, true); } else { self.pair(0x39, self.real(right), first, true); }
    }

    function compareConstant(self: &mut X64, left: u32, value: u64): void {
        if (value == 0) { self.compare(left, ZERO); return; }
        if (value < 0x80000000 || value >= 0xFFFFFFFF80000000) {
            self.withConstant(7, self.source(left), (value & 0xFFFFFFFF) as u32, true);
            return;
        }
        if (left == ZERO) {
            // The constant needs the other register.
            self.zero(RAX as u32);
            self.constant(SCRATCH, value);
            self.pair(0x39, R11 as u32, RAX as u32, true);
            return;
        }
        self.constant(SCRATCH, value);
        self.compare(left, SCRATCH);
    }

    function compareShort(self: &mut X64, left: u32, value: u32): void { self.withConstant(7, self.source(left), value, false); }

    function compareReduced(self: &mut X64, register: u32, size: usize, isSigned: bool): void {
        const real = self.real(register);
        self.extendReal(R11 as u32, real, size, isSigned);
        self.pair(0x39, real, R11 as u32, true);
    }

    function compareWide(self: &mut X64, low: u32, high: u32, otherLow: u32, otherHigh: u32, isEquality: bool): void {
        const (first, second) = (self.real(low), self.real(high));
        if (isEquality) {
            self.pair(0x31, self.real(otherLow), first, true);
            self.pair(0x31, self.real(otherHigh), second, true);
            self.pair(0x09, second, first, true);
        } else {
            self.pair(0x39, self.real(otherLow), first, true);
            self.pair(0x19, self.real(otherHigh), second, true);
        }
    }

    function set(self: &mut X64, to: u32, condition: Condition): void {
        const real = self.real(to);
        self.bytePair(0x0F90 | codeOf(condition), 0, real);
        self.bytePair(0x0FB6, real, real);
    }

    private function extendReal(self: &mut X64, to: u32, from: u32, size: usize, isSigned: bool): void {
        match (size) {
            1 => { if (isSigned) { self.pair(0x0FBE, to, from, true); } else { self.bytePair(0x0FB6, to, from); } },
            2 => { self.pair(isSigned ? 0x0FBF : 0x0FB7, to, from, isSigned); },
            4 => { if (isSigned) { self.pair(0x63, to, from, true); } else { self.pair(0x89, from, to, false); } },
            _ => { self.moveReal(to, from); },
        }
    }

    function extend(self: &mut X64, to: u32, from: u32, size: usize, isSigned: bool): void {
        if (from == ZERO) { self.zero(self.real(to)); return; }
        self.extendReal(self.real(to), self.real(from), size, isSigned);
    }

    function shiftRight(self: &mut X64, to: u32, from: u32, count: u32, isSigned: bool): void {
        self.move(to, from);
        self.pair(0xC1, isSigned ? 7 : 5, self.real(to), true);
        self.byte(count);
    }

    // Older processors have no instructions that count.
    function countBits(self: &mut X64, what: BitCount, to: u32, from: u32, size: usize): void {
        const target = self.real(to);
        if (what != BitCount.Ones) {
            // Without any bit, the instruction leaves the zero flag set.
            const isLeading = what == BitCount.Leading;
            const (found, end) = (self.label(), self.label());
            self.pair(isLeading ? 0x0FBD : 0x0FBC, target, self.source(from), true);
            self.jumpIf(Condition.NotEqual, found);
            self.constant(to, size as u64 * 8);
            self.jump(end);
            self.place(found);
            if (isLeading) {
                // size * 8 - 1 - position
                self.pair(0xF7, 3, target, true);
                self.withConstant(0, target, size as u32 * 8 - 1, true);
            }
            self.place(end);
            return;
        }
        // Add neighbors: single bits, then pairs, then groups of four.
        self.move(to, from);
        self.maskedShift(target, 1, 0x5555555555555555, true);
        self.maskedShift(target, 2, 0x3333333333333333, false);
        self.moveReal(R11 as u32, target);
        self.shiftReal(R11 as u32, 4);
        self.pair(0x01, R11 as u32, target, true);
        self.constant(SCRATCH, 0x0F0F0F0F0F0F0F0F);
        self.pair(0x21, R11 as u32, target, true);
        // The highest byte of this product is the sum of all bytes.
        self.constant(SCRATCH, 0x0101010101010101);
        self.pair(0x0FAF, target, R11 as u32, true);
        self.shiftReal(target, 56);
    }

    private function shiftReal(self: &mut X64, real: u32, count: u32): void {
        self.pair(0xC1, 5, real, true);
        self.byte(count);
    }

    // value - (value >> count & mask), or (value & mask) + (value >> count & mask)
    private function maskedShift(self: &mut X64, target: u32, count: u32, mask: u64, isSubtraction: bool): void {
        // Nothing else uses these two here.
        const (half, bits) = (R10 as u32, R11 as u32);
        self.moveReal(half, target);
        self.shiftReal(half, count);
        self.constant(SCRATCH, mask);
        self.pair(0x21, bits, half, true);
        if (isSubtraction) {
            self.pair(0x29, half, target, true);
        } else {
            self.pair(0x21, bits, target, true);
            self.pair(0x01, half, target, true);
        }
    }

    function add(self: &mut X64, to: u32, from: u32, distance: i64): void {
        if (distance == 0) { self.moveReal(self.real(to), self.real(from)); return; }
        self.memory(0x8D, self.real(to), Address { base: from, offset: distance }, true, false);
    }

    function addressOf(self: &mut X64, to: u32, place: Address): void { self.add(to, place.base, place.offset); }

    // Memory

    function load(self: &mut X64, to: u32, from: Address, size: usize, isSigned: bool): void {
        const (code, isWide): (u32, bool) = match (size) {
            1 => (isSigned ? 0x0FBE : 0x0FB6, isSigned),
            2 => (isSigned ? 0x0FBF : 0x0FB7, isSigned),
            4 => (isSigned ? 0x63 : 0x8B, isSigned),
            _ => (0x8B, true),
        };
        self.memory(code, self.real(to), from, isWide, false);
    }

    function store(self: &mut X64, from: u32, to: Address, size: usize): void {
        if (size == 2) { self.byte(0x66); }
        if (from != ZERO) { self.memory(size == 1 ? 0x88 : 0x89, self.real(from), to, size == 8, size == 1); return; }
        self.memory(size == 1 ? 0xC6 : 0xC7, 0, to, size == 8, false);
        match (size) {
            1 => { self.byte(0); },
            2 => {
                self.byte(0);
                self.byte(0);
            },
            _ => { self.word(0); },
        }
    }

    function copy(self: &mut X64, to: Address, from: Address, size: usize): void {
        let start: usize = 0;
        if (size > 256) {
            // The index runs from below zero to zero.
            start = size / 16 * 16;
            self.constant(SCRATCH, truncate<u64, i64>(0 - start as i64));
            const again = self.code.length;
            const end = start as i64;
            self.indexed(0x0F10, self.float(16), self.real(from.base), R11 as u32, 0, from.offset + end, false);
            self.indexed(0x0F11, self.float(16), self.real(to.base), R11 as u32, 0, to.offset + end, false);
            self.repeat(again);
        }
        for (const (offset, part) of pieces(size - start).intoIterator()) {
            const place = start + offset;
            if (part == 16) {
                self.loadFloat(16, from.plus(place), 16);
                self.storeFloat(16, to.plus(place), 16);
            } else {
                self.load(SCRATCH, from.plus(place), part, false);
                self.store(SCRATCH, to.plus(place), part);
            }
        }
    }

    // Add 16 to the index and go back unless it is zero now.
    private function repeat(self: &mut X64, again: usize): void {
        self.withConstant(0, R11 as u32, 16, true);
        self.byte(0x0F);
        self.byte(0x80 | codeOf(Condition.NotEqual));
        const position = self.later();
        self.patch(position, truncate<u32, i64>(again as i64 - self.code.length as i64));
    }

    function clear(self: &mut X64, to: Address, size: usize): void {
        const real = self.float(16);
        if (size >= 16) { self.pair(0x0F57, real, real, false); }
        let start: usize = 0;
        if (size > 256) {
            start = size / 16 * 16;
            self.constant(SCRATCH, truncate<u64, i64>(0 - start as i64));
            const again = self.code.length;
            self.indexed(0x0F11, real, self.real(to.base), R11 as u32, 0, to.offset + start as i64, false);
            self.repeat(again);
        }
        for (const (offset, part) of pieces(size - start).intoIterator()) {
            const place = to.plus(start + offset);
            if (part == 16) { self.storeFloat(16, place, 16); } else { self.store(ZERO, place, part); }
        }
    }

    // Floats. The prefix 0xF2 stands for 64 bits and 0xF3 for 32.

    function loadFloat(self: &mut X64, to: u32, from: Address, size: usize): void {
        self.memory(match (size) { 4 => 0xF30F10, 8 => 0xF20F10, _ => 0x0F10 }, self.float(to), from, false, false);
    }

    function storeFloat(self: &mut X64, from: u32, to: Address, size: usize): void {
        self.memory(match (size) { 4 => 0xF30F11, 8 => 0xF20F11, _ => 0x0F11 }, self.float(from), to, false, false);
    }

    private function moveVector(self: &mut X64, to: u32, from: u32): void { if (to != from) { self.pair(0x0F28, to, from, false); } }

    function moveFloat(self: &mut X64, to: u32, from: u32): void { self.moveVector(self.float(to), self.float(from)); }

    function negateFloat(self: &mut X64, to: u32, from: u32, isSingle: bool): void {
        self.constant(SCRATCH, isSingle ? 0x80000000 : 0x8000000000000000);
        self.floatFromBits(16, SCRATCH, false);
        self.moveFloat(to, from);
        self.pair(0x0F57, self.float(to), self.float(16), false);
    }

    function computeFloats(self: &mut X64, operation: FloatOperation, to: u32, left: u32, right: u32, isSingle: bool): void {
        const target = self.float(to);
        let other = self.float(right);
        if (to == right && to != left) {
            other = self.float(16);
            self.moveVector(other, target);
        }
        self.moveVector(target, self.float(left));
        const code: u32 = match (operation) { Add => 0x0F58, Subtract => 0x0F5C, Multiply => 0x0F59, Divide => 0x0F5E };
        self.pair(code | (isSingle ? 0xF30000 : 0xF20000), target, other, false);
    }

    function compareFloats(self: &mut X64, relation: Condition, left: u32, right: u32, isSingle: bool): Condition {
        const (first, second) = (self.float(left), self.float(right));
        const code: u32 = isSingle ? 0x0F2E : 0x660F2E;
        match (relation) {
            Equal | NotEqual => {
                // The flags cannot tell equal from not a number, so this fills a
                // register with ones or zeros.
                const mask = self.float(16);
                self.moveVector(mask, first);
                self.pair(isSingle ? 0xF30FC2 : 0xF20FC2, mask, second, false);
                self.byte(0);
                self.pair(0x660F7E, mask, R11 as u32, false);
                self.pair(0x85, R11 as u32, R11 as u32, false);
                return relation == Condition.Equal ? Condition.NotEqual : Condition.Equal;
            },
            // Only these two are false for values that are not numbers.
            Less => { self.pair(code, second, first, false); return Condition.Above; },
            LessEqual => { self.pair(code, second, first, false); return Condition.AboveEqual; },
            Greater => { self.pair(code, first, second, false); return Condition.Above; },
            _ => { self.pair(code, first, second, false); return Condition.AboveEqual; },
        }
    }

    function convertFloat(self: &mut X64, to: u32, from: u32, toSingle: bool): void {
        self.pair(toSingle ? 0xF20F5A : 0xF30F5A, self.float(to), self.float(from), false);
    }

    function floatFromInteger(self: &mut X64, to: u32, from: u32, isSigned: bool, toSingle: bool): void {
        const target = self.float(to);
        const code: u32 = toSingle ? 0xF30F2A : 0xF20F2A;
        const value = self.source(from);
        // The instruction keeps the upper half, and would wait for it.
        self.pair(0x0F57, target, target, false);
        if (isSigned) { self.pair(code, target, value, true); return; }
        const (isLarge, end) = (self.label(), self.label());
        self.pair(0x85, value, value, true);
        self.jumpIf(Condition.Negative, isLarge);
        self.pair(code, target, value, true);
        self.jump(end);
        self.place(isLarge);
        // Halve it, but keep the lowest bit for rounding, and double the result.
        const (half, bit) = (R11 as u32, R10 as u32);
        self.moveReal(half, value);
        self.moveReal(bit, half);
        self.shiftReal(half, 1);
        self.withConstant(4, bit, 1, true);
        self.pair(0x09, bit, half, true);
        self.pair(code, target, half, true);
        self.pair(toSingle ? 0xF30F58 : 0xF20F58, target, target, false);
        self.place(end);
    }

    function floatToInteger(self: &mut X64, to: u32, from: u32, isSigned: bool): void {
        const (target, value) = (self.real(to), self.float(from));
        if (isSigned) { self.pair(0xF20F2C, target, value, true); return; }
        // Numbers from 2^63 go through the signed range, and the highest bit
        // comes back at the end.
        const (isLarge, end, half) = (self.label(), self.label(), self.float(16));
        self.constant(SCRATCH, 0x43E0000000000000);
        self.floatFromBits(16, SCRATCH, false);
        self.pair(0x660F2E, value, half, false);
        self.jumpIf(Condition.AboveEqual, isLarge);
        self.pair(0xF20F2C, target, value, true);
        self.jump(end);
        self.place(isLarge);
        // Add the negative number, because the register has to be the target.
        self.constant(SCRATCH, 0xC3E0000000000000);
        self.floatFromBits(16, SCRATCH, false);
        self.pair(0xF20F58, half, value, false);
        self.pair(0xF20F2C, target, half, true);
        self.constant(SCRATCH, 0x8000000000000000);
        self.pair(0x31, R11 as u32, target, true);
        self.place(end);
    }

    function floatFromBits(self: &mut X64, to: u32, from: u32, isSingle: bool): void {
        if (from == ZERO) {
            const target = self.float(to);
            self.pair(0x0F57, target, target, false);
            return;
        }
        self.pair(0x660F6E, self.float(to), self.real(from), !isSingle);
    }

    // Others

    function atomic(self: &mut X64, operation: Atomic, pointer: u32, value: u32, other: u32, size: usize, isSigned: bool): void {
        const place = at(pointer);
        match (operation) {
            Load => { self.load(9, place, size, isSigned); return; },
            Store | Swap => {
                self.move(SCRATCH, value);
                self.exchange(0x87, R11 as u32, place, size, false);
                if (operation == Atomic.Swap) { self.extend(9, SCRATCH, size, isSigned); }
                return;
            },
            Add | Subtract => {
                self.move(SCRATCH, value);
                if (operation == Atomic.Subtract) { self.pair(0xF7, 3, R11 as u32, true); }
                self.exchange(0x0FC1, R11 as u32, place, size, true);
                self.extend(9, SCRATCH, size, isSigned);
                return;
            },
            CompareSwap => {
                const next = self.source(other);
                self.move(9, value);
                self.exchange(0x0FB1, next, place, size, true);
            },
            And | Or => {
                const again = self.label();
                self.load(9, place, size, isSigned);
                self.place(again);
                self.move(SCRATCH, value);
                self.pair(operation == Atomic.And ? 0x21 : 0x09, RAX as u32, R11 as u32, true);
                self.exchange(0x0FB1, R11 as u32, place, size, true);
                self.jumpIf(Condition.NotEqual, again);
            },
        }
        self.extend(9, 9, size, isSigned);
    }

    // The number for bytes is always one below.
    private function exchange(self: &mut X64, code: u32, real: u32, place: Address, size: usize, isLocked: bool): void {
        if (isLocked) { self.byte(0xF0); }
        if (size == 2) { self.byte(0x66); }
        self.memory(size == 1 ? code - 1 : code, real, place, size == 8, size == 1);
    }

    function fence(self: &mut X64): void { for (const value of [0x0F as u32, 0xAE, 0xF0]) { self.byte(*value); } }

    // For the optimizer

    function bank(self: &X64): Bank {
        if (self.abi == Abi.Windows) { return Bank { usable: 0x4FFC707F8200F, lost: 0xF003F0400200F, passing: 0xF0000000F, callee: 9, spare: 19 }; }
        return Bank { usable: 0x7FFF04F8203F, lost: 0xFFFFFFFF0400203F, passing: 0xFF0000003F, callee: 9, spare: 16 };
    }

    function canonical(self: &X64, register: u32): u32 {
        if (register >= 32) { return register; }
        for (const other of [26 as u32, 13, 0, 1, 2, 3, 4, 5, 19, 20, 21, 22, 23, 24, 25]) {
            if (self.general[*other] == self.general[register]) { return *other; }
        }
        return register;
    }

    function takesConstant(self: &X64, operation: Operation, value: u64, isLong: bool): bool {
        return match (operation) {
            MultiplyHigh => false,
            ShiftLeft | ShiftRight | ShiftRightUnsigned => true,
            _ => !isLong || value < 0x80000000 || value >= 0xFFFFFFFF80000000,
        };
    }

    function takesShift(self: &X64, operation: Operation, how: Shift, count: u32): bool { return operation == Operation.Add && how == Shift.Left && count <= 3; }

    function takesIndex(self: &X64, size: usize, shift: u32, isShort: bool, offset: u64): bool { return shift <= 3 && !isShort && offset < 0x40000000; }

    function hasMultiplyAdd(self: &X64): bool { return false; }

    function changes(self: &X64, work: Work): Changes {
        const bit = (real: u8): u64 => {
            for (const other of [26 as u32, 13, 0, 1, 2, 3, 4, 5]) { if (self.general[*other] == real) { return 1 as u64 << *other as u64; } }
            return 0;
        };
        return match (work) {
            Shift => Changes { ...NO_CHANGES, during: bit(RCX) },
            Divide | MultiplyUpper | MultiplyCheckedLong => Changes { ...NO_CHANGES, during: bit(RAX) | bit(RDX) },
            CountOnes | UnsignedToFloat => Changes { ...NO_CHANGES, during: bit(R10), late: bit(R10) },
            Atomic => Changes { ...NO_CHANGES, early: bit(RAX) },
            _ => NO_CHANGES,
        };
    }

    function setConstant(self: &mut X64, to: u32, value: u64, isLong: bool): void {
        const own = isLong ? value : value & 0xFFFFFFFF;
        if (own != 0) { self.constant(to, own); return; }
        const real = self.real(to);
        self.pair(0x31, real, real, false);
    }

    private function constantReal(self: &mut X64, group: u32, real: u32, value: u64, isLong: bool): void {
        self.withConstant(group, real, (value & 0xFFFFFFFF) as u32, isLong);
    }

    function calculate(self: &mut X64, operation: Operation, to: u32, left: u32, right: Second, isLong: bool): void {
        const target = self.real(to);
        if (!right.isConstant) {
            match (operation) {
                ShiftLeft | ShiftRight | ShiftRightUnsigned => { self.shiftBy(operation, target, self.source(left), self.real(right.register), isLong); },
                Multiply => {
                    const other = self.arrange(target, self.source(left), self.real(right.register), true);
                    self.pair(0x0FAF, target, other, isLong);
                },
                Add if (left != ZERO && right.register != ZERO && (right.shift != 0 || to != left && to != right.register)) => {
                    self.indexed(0x8D, target, self.real(left), self.real(right.register), right.shift, 0, isLong);
                },
                _ => { self.simple(operation, target, left, right.register, true, isLong ? 8 : 4); },
            }
            return;
        }
        const first = self.source(left);
        match (operation) {
            Multiply => {
                self.pair(0x69, target, first, isLong);
                self.word((right.value & 0xFFFFFFFF) as u32);
            },
            Add | Subtract if (target != first) => {
                const value = truncate<i32, u64>(right.value) as i64;
                self.opcode(0x8D, isLong, target, 0, first, false);
                self.place8(target, first, operation == Operation.Add ? value : -value);
            },
            ShiftLeft | ShiftRight | ShiftRightUnsigned => {
                self.moveReal(target, first);
                self.pair(0xC1, match (operation) { ShiftLeft => 4, ShiftRight => 7, _ => 5 }, target, isLong);
                self.byte((right.value & (isLong ? 63 : 31)) as u32);
            },
            _ => {
                self.moveReal(target, first);
                self.constantReal(match (operation) { Add => 0, Or => 1, And => 4, Subtract => 5, _ => 6 }, target, right.value, isLong);
            },
        }
    }

    // The distance has to be in rcx.
    private function shiftBy(self: &mut X64, operation: Operation, target: u32, first: u32, distance: u32, isLong: bool): void {
        const kind: u32 = match (operation) { ShiftLeft => 4, ShiftRight => 7, _ => 5 };
        const isApart = target != RCX as u32 && first != RCX as u32 && target != distance;
        const own = isApart ? target : R11 as u32;
        self.moveReal(own, first);
        self.moveReal(RCX as u32, distance);
        self.pair(0xD3, kind, own, isLong);
        self.moveReal(target, own);
    }

    function calculateChecked(self: &mut X64, operation: Operation, to: u32, left: u32, right: Second, size: usize, isSigned: bool): Condition {
        const isLong = size == 8;
        if (operation == Operation.Multiply && !isSigned && size >= 4) {
            if (isLong) { return self.checked(operation, to, left, right.register, size, isSigned); }
            // The exact result fits into 64 bits.
            const target = self.real(to);
            self.pair(0x89, self.real(right.register), R11 as u32, false);
            self.pair(0x89, self.real(left), target, false);
            self.pair(0x0FAF, target, R11 as u32, true);
            self.compareReduced(to, size, isSigned);
            return Condition.NotEqual;
        }
        if (right.isConstant && operation != Operation.Multiply) {
            // A shorter instruction would not change the flags.
            const target = self.real(to);
            self.moveReal(target, self.source(left));
            self.constantReal(operation == Operation.Add ? 0 : 5, target, right.value, isLong);
        } else if (operation == Operation.Multiply || size < 4) {
            self.calculate(operation, to, left, right, isLong);
        } else {
            self.simple(operation, self.real(to), left, right.register, true, size);
        }
        if (size >= 4) { return isSigned ? Condition.Overflow : Condition.Below; }
        const real = self.real(to);
        self.extendReal(R11 as u32, real, size, isSigned);
        self.pair(0x39, real, R11 as u32, false);
        return Condition.NotEqual;
    }

    function multiplyAdd(self: &mut X64, to: u32, left: u32, right: u32, other: u32, isSubtraction: bool, isLong: bool): void { self.stop(); }

    function multiplyUpper(self: &mut X64, to: u32, left: u32, right: u32, isSigned: bool): void {
        const (first, second) = (self.real(left), self.real(right));
        const other = second == RAX as u32 ? first : second;
        self.moveReal(RAX as u32, second == RAX as u32 ? second : first);
        self.pair(0xF7, isSigned ? 5 : 4, other, true);
        self.moveReal(self.real(to), RDX as u32);
    }

    function divideBy(self: &mut X64, to: u32, left: u32, right: u32, isSigned: bool, isLong: bool, isRemainder: bool): void {
        const end = self.label();
        if (isSigned && isRemainder) {
            // Dividing the smallest number by -1 would stop the program, and the
            // rest is always zero.
            const fine = self.label();
            self.constantReal(7, self.real(right), 0xFFFFFFFFFFFFFFFF, isLong);
            self.jumpIf(Condition.NotEqual, fine);
            self.zero(RDX as u32);
            self.jump(end);
            self.place(fine);
        }
        let divisor = self.real(right);
        if (divisor == RAX as u32 || divisor == RDX as u32) {
            self.moveReal(R11 as u32, divisor);
            divisor = R11 as u32;
        }
        if (left == ZERO) { self.zero(RAX as u32); } else { self.moveReal(RAX as u32, self.real(left)); }
        if (isSigned) {
            if (isLong) { self.byte(0x48); }
            self.byte(0x99);
        } else {
            self.zero(RDX as u32);
        }
        self.pair(0xF7, isSigned ? 7 : 6, divisor, isLong);
        self.place(end);
        self.moveReal(self.real(to), isRemainder ? RDX as u32 : RAX as u32);
    }

    function compareWith(self: &mut X64, left: u32, right: Second, isLong: bool): void {
        const first = self.source(left);
        if (right.isConstant && right.value != 0) { self.constantReal(7, first, right.value, isLong); return; }
        if (right.isConstant) { self.pair(0x85, first, first, isLong); return; }
        self.pair(0x39, self.real(right.register), first, isLong);
    }

    function extendTo(self: &mut X64, to: u32, from: u32, size: usize, isSigned: bool, isLong: bool): void { self.extend(to, from, size, isSigned); }

    function choose(self: &mut X64, to: u32, condition: Condition, yes: u32, no: u32, isFloat: bool, isLong: bool): void {
        if (isFloat) {
            const end = self.label();
            if (to == yes) {
                self.jumpIf(condition, end);
                self.moveFloat(to, no);
            } else {
                self.moveFloat(to, no);
                self.jumpIf(opposite(condition), end);
                self.moveFloat(to, yes);
            }
            self.place(end);
            return;
        }
        const target = self.real(to);
        if (to == yes) { self.pair(0x0F40 | codeOf(opposite(condition)), target, self.source(no), true); return; }
        const other = self.source(yes);
        self.move(to, no);
        self.pair(0x0F40 | codeOf(condition), target, other, true);
    }

    function jumpIfNothing(self: &mut X64, register: u32, isLong: bool, label: u32): void {
        const real = self.source(register);
        self.pair(0x85, real, real, isLong);
        self.jumpIf(Condition.Equal, label);
    }

    function jumpIfSomething(self: &mut X64, register: u32, isLong: bool, label: u32): void {
        const real = self.source(register);
        self.pair(0x85, real, real, isLong);
        self.jumpIf(Condition.NotEqual, label);
    }

    private function accessIndexed(self: &mut X64, code: u32, register: u32, place: Indexed, isWide: bool, isByte: bool): void {
        const (base, index) = (self.real(place.base), self.real(place.index));
        self.opcode(code, isWide, register, index, base, isByte);
        const isSmall = place.offset >= -128 && place.offset < 128;
        self.byte((isSmall ? 0x44 as u32 : 0x84) | (register & 7) << 3);
        self.byte(place.shift << 6 | (index & 7) << 3 | base & 7);
        const offset = truncate<u32, i64>(place.offset);
        if (isSmall) { self.byte(offset & 255); } else { self.word(offset); }
    }

    function loadIndexed(self: &mut X64, to: u32, from: Indexed, size: usize, isSigned: bool, isFloat: bool): void {
        if (!from.hasIndex) {
            const place = Address { base: from.base, offset: from.offset };
            if (isFloat) { self.loadFloat(to, place, size); } else { self.load(to, place, size, isSigned); }
            return;
        }
        if (isFloat) { self.accessIndexed(size == 4 ? 0xF30F10 : size == 8 ? 0xF20F10 : 0x0F10, self.float(to), from, false, false); return; }
        const (code, isWide): (u32, bool) = match (size) {
            1 => (isSigned ? 0x0FBE : 0x0FB6, isSigned),
            2 => (isSigned ? 0x0FBF : 0x0FB7, isSigned),
            4 => (isSigned ? 0x63 : 0x8B, isSigned),
            _ => (0x8B, true),
        };
        self.accessIndexed(code, self.real(to), from, isWide, false);
    }

    function storeIndexed(self: &mut X64, from: u32, to: Indexed, size: usize, isFloat: bool): void {
        if (!to.hasIndex) {
            const place = Address { base: to.base, offset: to.offset };
            if (isFloat) { self.storeFloat(from, place, size); } else { self.store(from, place, size); }
            return;
        }
        if (isFloat) { self.accessIndexed(size == 4 ? 0xF30F11 : size == 8 ? 0xF20F11 : 0x0F11, self.float(from), to, false, false); return; }
        const real = self.source(from);
        if (size == 2) { self.byte(0x66); }
        self.accessIndexed(size == 1 ? 0x88 : 0x89, real, to, size == 8, size == 1);
    }

    function countBitsOf(self: &mut X64, what: BitCount, to: u32, from: u32, size: usize): void {
        if (size == 8) { self.countBits(what, to, from, size); return; }
        self.pair(0x89, self.source(from), R11 as u32, false);
        self.countBits(what, to, SCRATCH, size);
    }

    function swapBytes(self: &mut X64, to: u32, from: u32, size: usize): void {
        self.move(to, from);
        const real = self.real(to);
        self.opcode(0x0FC8 | real & 7, size == 8, 0, 0, real, false);
        if (size > 2) { return; }
        // The two bytes are in the upper half of 32 bits now.
        self.pair(0xC1, 5, real, false);
        self.byte(16);
    }

    function increment(self: &mut X64, to: u32, from: u32, condition: Condition, isLong: bool): void {}

    function rotateRight(self: &mut X64, to: u32, from: u32, count: u32, isLong: bool): void {
        self.move(to, from);
        self.pair(0xC1, 1, self.real(to), isLong);
        self.byte(count);
    }

    function takesBits(self: &X64): bool { return false; }

    function takeBits(self: &mut X64, to: u32, from: u32, first: u32, count: u32, isLong: bool): void {}

    function changeFloat(self: &mut X64, change: FloatChange, to: u32, from: u32, isSingle: bool): void {
        if (change == FloatChange.Root) { self.pair(isSingle ? 0xF30F51 : 0xF20F51, self.float(to), self.float(from), false); return; }
        // Everything except the sign
        self.constant(SCRATCH, isSingle ? 0x7FFFFFFF : 0x7FFFFFFFFFFFFFFF);
        self.floatFromBits(16, SCRATCH, false);
        self.moveFloat(to, from);
        self.pair(0x0F54, self.float(to), self.float(16), false);
    }

    function setFloat(self: &mut X64, to: u32, bits: u64, isSingle: bool): void {
        if (bits == 0) { self.floatFromBits(to, ZERO, isSingle); return; }
        self.constant(SCRATCH, bits);
        self.floatFromBits(to, SCRATCH, isSingle);
    }

    function integerToFloat(self: &mut X64, to: u32, from: u32, isSigned: bool, isLong: bool, toSingle: bool): void {
        if (isLong) { self.floatFromInteger(to, from, isSigned, toSingle); return; }
        if (!isSigned) {
            self.pair(0x89, self.source(from), R11 as u32, false);
            self.floatFromInteger(to, SCRATCH, true, toSingle);
            return;
        }
        const target = self.float(to);
        self.pair(0x0F57, target, target, false);
        self.pair(toSingle ? 0xF30F2A : 0xF20F2A, target, self.source(from), false);
    }

    function floatToBits(self: &mut X64, to: u32, from: u32, isSingle: bool): void { self.pair(0x660F7E, self.float(from), self.real(to), !isSingle); }

    function enterFrame(self: &mut X64, size: usize): usize | null {
        self.byte(0x55);
        self.pair(0x89, RSP as u32, RBP as u32, true);
        if (size == 0) { return null; }
        if (size < 4096) { self.withConstant(5, RSP as u32, size as u32, true); return null; }
        self.byte(0xB8);
        self.word(size as u32);
        return self.callLater();
    }

    function alignCode(self: &mut X64): void { while (self.code.length % 16 != 0) { self.byte(0xCC); } }

    function leaveDirectly(self: &mut X64): void { self.byte(0xC3); }

    function joinAccesses(self: &mut X64, isOn: bool): void {}

    function settle(self: &mut X64): void {}

    function movePair(self: &mut X64, first: u32, second: u32, place: Address, isLoad: bool): bool { return false; }

    function pushPair(self: &mut X64, first: u32, second: u32, size: usize, isLoad: bool): void {}

    function canPush(self: &X64, first: u32, second: u32, size: usize): bool { return false; }

    function leavePlain(self: &mut X64): void { self.leave(); }

    function hasLanes(self: &X64, work: LaneWork, size: usize): bool {
        return match (work) { Multiply => size == 2, Equal | Less => size < 8, LessUnsigned => false, Minimum | Maximum => size == 2, MinimumUnsigned | MaximumUnsigned => size == 1, _ => true };
    }

    function calculateLanes(self: &mut X64, given: LaneWork, to: u32, first: u32, second: u32, size: usize): void {
        // There is only "greater" for integers.
        const work = given;
        const (left, right) = work == LaneWork.Less ? (second, first) : (first, second);
        const target = self.float(to);
        let other = self.float(right);
        if (to == right && to != left) {
            other = self.float(16);
            self.moveVector(other, target);
        }
        self.moveVector(target, self.float(left));
        const prefix: u32 = size == 8 ? 0x660000 : 0;
        const code: u32 = match (work) {
            Add => match (size) { 1 => 0x660FFC, 2 => 0x660FFD, 4 => 0x660FFE, _ => 0x660FD4 },
            Subtract => match (size) { 1 => 0x660FF8, 2 => 0x660FF9, 4 => 0x660FFA, _ => 0x660FFB },
            Multiply => 0x660FD5,
            And => 0x660FDB,
            Or => 0x660FEB,
            Xor => 0x660FEF,
            FloatAdd => prefix | 0x0F58,
            FloatSubtract => prefix | 0x0F5C,
            FloatMultiply => prefix | 0x0F59,
            FloatDivide => prefix | 0x0F5E,
            MultiplyWide => 0x660FF4,
            Equal => match (size) { 1 => 0x660F74, 2 => 0x660F75, _ => 0x660F76 },
            Less | LessUnsigned => match (size) { 1 => 0x660F64, 2 => 0x660F65, _ => 0x660F66 },
            FloatEqual | FloatLess | FloatAtMost => prefix | 0x0FC2,
            Minimum => 0x660FEA,
            Maximum => 0x660FEE,
            MinimumUnsigned => 0x660FDA,
            MaximumUnsigned => 0x660FDE,
        };
        self.pair(code, target, other, false);
        match (work) { FloatEqual => { self.byte(0); }, FloatLess => { self.byte(1); }, FloatAtMost => { self.byte(2); }, _ => {} }
    }

    // Counts of numbers with one byte, and of signed ones with eight, need
    // instructions that not every processor has.
    function shiftLanes(self: &mut X64, to: u32, from: u32, count: u32, size: usize, isLeft: bool, isSigned: bool): void {
        const target = self.float(to);
        self.floatFromBits(16, count, true);
        self.moveVector(target, self.float(from));
        const unit: u32 = match (size) { 2 => 1, 4 => 2, _ => 3 };
        self.pair((isLeft ? 0x660FF0 as u32 : isSigned ? 0x660FE0 : 0x660FD0) | unit, target, self.float(16), false);
    }

    // Copy a vector with its numbers of four bytes in another order.
    private function reorder(self: &mut X64, to: u32, from: u32, order: u32): void {
        self.pair(0x660F70, to, from, false);
        self.byte(order);
    }

    function spread(self: &mut X64, to: u32, from: u32, size: usize, isFloat: bool): void {
        const target = self.float(to);
        if (isFloat) { self.moveVector(target, self.float(from)); } else { self.floatFromBits(to, from, size < 8); }
        if (size == 8) { self.pair(0x660F6C, target, target, false); return; }
        if (size == 1) { self.pair(0x660F60, target, target, false); }
        if (size < 4) { self.pair(0xF20F70, target, target, false); self.byte(0); }
        self.reorder(target, target, 0);
    }

    function joinLanes(self: &mut X64, to: u32, first: u32, second: u32, size: usize): void {
        const target = self.float(to);
        let other = self.float(second);
        if (to == second && to != first) {
            other = self.float(16);
            self.moveVector(other, target);
        }
        self.moveVector(target, self.float(first));
        self.pair(size == 8 ? 0x660F14 : 0x0F14, target, other, false);
    }

    function takeLane(self: &mut X64, to: u32, from: u32, place: u32, size: usize): void {
        if (place == 0) { self.moveFloat(to, from); } else { self.reorder(self.float(to), self.float(from), size == 8 ? 0xEE : 0x55); }
    }

    function chooseLanes(self: &mut X64, to: u32, mask: u32, yes: u32, no: u32): void {
        const (target, rest) = (self.float(to), self.float(16));
        self.moveVector(rest, self.float(mask));
        self.pair(0x660FDF, rest, self.float(no), false);
        if (to == mask) { self.pair(0x660FDB, target, self.float(yes), false); } else {
            self.moveVector(target, self.float(yes));
            self.pair(0x660FDB, target, self.float(mask), false);
        }
        self.pair(0x660FEB, target, rest, false);
    }

    function anyLane(self: &mut X64, to: u32, from: u32): void {
        // The highest bit of every byte
        self.pair(0x660FD7, self.real(to), self.float(from), false);
    }

    function canShiftLanes(self: &X64, size: usize, isSigned: bool): bool { return size > 1 && (size < 8 || !isSigned); }

    function sumPairs(self: &mut X64, to: u32, from: u32, size: usize, wanted: usize, _: bool): void {
        const (target, part) = (self.float(to), self.float(16));
        if (size == 1 && wanted == 8) {
            // The differences to zero, already added up
            self.pair(0x660FEF, part, part, false);
            self.moveVector(target, self.float(from));
            self.pair(0x660FF6, target, part, false);
            return;
        }
        self.moveVector(target, self.float(from));
        let own = size;
        while (own < wanted) {
            // Each half of a number becomes one with its size.
            self.moveVector(part, target);
            self.shiftLanesBy(part, own, false);
            self.shiftLanesBy(target, own, true);
            self.shiftLanesBy(target, own, false);
            self.pair(match (own) { 1 => 0x660FFD as u32, 2 => 0x660FFE, _ => 0x660FD4 }, target, part, false);
            own *= 2;
        }
    }

    // Shift numbers with two halves of some bytes by one of them.
    private function shiftLanesBy(self: &mut X64, register: u32, half: usize, isLeft: bool): void {
        const code: u32 = match (half) { 1 => 0x660F71, 2 => 0x660F72, _ => 0x660F73 };
        self.pair(code, isLeft ? 6 : 2, register, false);
        self.byte(half as u32 * 8);
    }

    // The last step would need a shift that only recent processors have.
    function canSumPairs(self: &X64, _: usize, isSigned: bool): bool { return !isSigned; }

    function sumLanes(self: &mut X64, to: u32, from: u32, size: usize, work: LaneWork): void {
        const (part, source) = (self.float(16), self.float(from));
        if (work == LaneWork.FloatAdd) {
            self.reorder(part, source, size == 8 ? 0xEE : 0x55);
            self.moveFloat(to, from);
            self.pair(size == 8 ? 0xF20F58 : 0xF30F58, self.float(to), part, false);
            return;
        }
        if (work != LaneWork.Add) { return self.chooseFrom(to, from, size, work); }
        self.reorder(part, source, 0x4E);
        self.pair(size == 8 ? 0x660FD4 : 0x660FFE, part, source, false);
        if (size == 8) { self.floatToBits(to, 16, false); return; }
        // Two sums are next to each other now.
        const (half, target) = (R11 as u32, self.real(to));
        self.pair(0x660F7E, part, half, true);
        self.pair(0x89, half, target, false);
        self.shiftReal(half, 32);
        self.pair(0x01, half, target, false);
    }

    // The smallest or largest number, if both halves have theirs at the start.
    private function chooseFrom(self: &mut X64, to: u32, from: u32, size: usize, work: LaneWork): void {
        const (part, source) = (self.float(16), self.float(from));
        const code: u32 = match (work) { Minimum => 0x660FEA, Maximum => 0x660FEE, MinimumUnsigned => 0x660FDA, _ => 0x660FDE };
        self.reorder(part, source, 0x4E);
        self.pair(code, part, source, false);
        self.pair(0x660F7E, part, self.real(to), false);
        self.extend(to, to, size, work == LaneWork.Minimum || work == LaneWork.Maximum);
    }

    function needsHalves(self: &X64): bool { return true; }

    function alignStack(self: &mut X64): void { self.withConstant(5, RSP as u32, self.abi == Abi.Windows ? 40 : 8, true); }
}

// Conditions in the order of their enum.
function codeOf(condition: Condition): u32 {
    return match (condition) {
        Equal => 4, NotEqual => 5, AboveEqual => 3, Below => 2, Negative => 8, Positive => 9, Overflow => 0, NoOverflow => 1,
        Above => 7, BelowEqual => 6, GreaterEqual => 13, Less => 12, Greater => 15, LessEqual => 14,
    };
}
