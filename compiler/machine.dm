// What the code generator asks of a processor. Each request becomes one or a
// few instructions in `arm64.dm` or `x64.dm`.
//
// Registers have the numbers that 64-bit ARM gives them. The assembler for
// x86-64 has fewer and translates these numbers to its own.
import { Processor, System } from "std/os";

// Where a program runs.
export struct Platform {
    processor: Processor;
    system: System;
}

// Reads as zero and ignores writes, or is the stack pointer in an address.
export const ZERO: u32 = 31;
export const STACK: u32 = 31;
export const FRAME: u32 = 29;

// Neighbors are opposites.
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

export enum Operation { Add, Subtract, Multiply, MultiplyHigh, And, Or, Xor, ShiftLeft, ShiftRight, ShiftRightUnsigned }

export enum FloatOperation { Add, Subtract, Multiply, Divide }

export enum BitCount { Ones, Leading, Trailing }

export enum Atomic { Load, Store, Swap, Add, Subtract, And, Or, CompareSwap }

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

// Divide a number of bytes into accesses. The last ones can overlap.
export function pieces(size: usize): Vector<(usize, usize)> {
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

// Which registers have a role that depends on the processor.
export struct Roles {
    isX64: bool;
    // First register of a result, and the one with the address of a result in
    // memory.
    result: u32;
    indirect: u32;
    // How many registers hold locals, because functions have to preserve them.
    saved: u32;
    savedVectors: u32;
    // The last register that can help with an index inside an index.
    lastSpare: u32;
}

// Writes the instructions of a processor.
export interface Machine {
    function roles(self: &Self): Roles;
    // The number of a register in the tables for debuggers. Registers for
    // floats count from 32.
    function debugNumber(self: &Self, register: u32): u32;
    // Bytes that were written so far.
    function position(self: &Self): usize;
    function bytes(self: &Self): Vector<u8>;
    // Whether a jump was longer than its instruction allows.
    function isTooFar(self: &Self): bool;
    function label(self: &mut Self): u32;
    function place(self: &mut Self, label: u32): void;
    function jump(self: &mut Self, label: u32): void;
    function jumpIf(self: &mut Self, condition: Condition, label: u32): void;
    function jumpIfZero(self: &mut Self, register: u32, label: u32): void;
    function jumpIfNotZero(self: &mut Self, register: u32, label: u32): void;
    function finish(self: &mut Self): void;
    function move(self: &mut Self, to: u32, from: u32): void;
    function constant(self: &mut Self, to: u32, value: u64): void;
    function compute(self: &mut Self, operation: Operation, to: u32, left: u32, right: u32): void;
    function invert(self: &mut Self, to: u32, from: u32): void;
    // Compute with numbers of a size, and tell what holds if the result does not
    // fit.
    function checked(self: &mut Self, operation: Operation, to: u32, left: u32, right: u32, size: usize, isSigned: bool): Condition;
    // The caller made sure that the divisor is not zero and that the result
    // fits.
    function divide(self: &mut Self, to: u32, left: u32, right: u32, isSigned: bool): void;
    function remainder(self: &mut Self, to: u32, left: u32, right: u32, isSigned: bool): void;
    // to = base + index * size
    function addScaled(self: &mut Self, to: u32, base: u32, index: u32, size: usize): void;
    // Subtract one and compare the result with zero.
    function decrement(self: &mut Self, register: u32): void;
    function compare(self: &mut Self, left: u32, right: u32): void;
    function compareConstant(self: &mut Self, left: u32, value: u64): void;
    // Compare the lower 32 bits with a small constant.
    function compareShort(self: &mut Self, left: u32, value: u32): void;
    // Compare a register with itself reduced to an integer of a few bytes.
    function compareReduced(self: &mut Self, register: u32, size: usize, isSigned: bool): void;
    // Compare numbers in two registers each, either to find out whether they are
    // equal or for their order.
    function compareWide(self: &mut Self, low: u32, high: u32, otherLow: u32, otherHigh: u32, isEquality: bool): void;
    function set(self: &mut Self, to: u32, condition: Condition): void;
    // Keep the low bytes and fill the others with zeros or the sign.
    function extend(self: &mut Self, to: u32, from: u32, size: usize, isSigned: bool): void;
    function shiftRight(self: &mut Self, to: u32, from: u32, count: u32, isSigned: bool): void;
    function countBits(self: &mut Self, what: BitCount, to: u32, from: u32, size: usize): void;
    // Both registers can be the stack pointer.
    function add(self: &mut Self, to: u32, from: u32, distance: i64): void;
    function addressOf(self: &mut Self, to: u32, place: Address): void;
    function load(self: &mut Self, to: u32, from: Address, size: usize, isSigned: bool): void;
    function store(self: &mut Self, from: u32, to: Address, size: usize): void;
    function copy(self: &mut Self, to: Address, from: Address, size: usize): void;
    function clear(self: &mut Self, to: Address, size: usize): void;
    function loadFloat(self: &mut Self, to: u32, from: Address, size: usize): void;
    function storeFloat(self: &mut Self, from: u32, to: Address, size: usize): void;
    function moveFloat(self: &mut Self, to: u32, from: u32): void;
    function negateFloat(self: &mut Self, to: u32, from: u32, isSingle: bool): void;
    function computeFloats(self: &mut Self, operation: FloatOperation, to: u32, left: u32, right: u32, isSingle: bool): void;
    // Returns the condition that holds when the relation does. Nothing is
    // related to a value that is not a number, except that it differs.
    function compareFloats(self: &mut Self, relation: Condition, left: u32, right: u32, isSingle: bool): Condition;
    function convertFloat(self: &mut Self, to: u32, from: u32, toSingle: bool): void;
    function floatFromInteger(self: &mut Self, to: u32, from: u32, isSigned: bool, toSingle: bool): void;
    function floatToInteger(self: &mut Self, to: u32, from: u32, isSigned: bool): void;
    function floatFromBits(self: &mut Self, to: u32, from: u32, isSingle: bool): void;
    // The result is the value from before, in register 9, and the address is in
    // another one. Registers 12 and 13 may change.
    function atomic(self: &mut Self, operation: Atomic, pointer: u32, value: u32, other: u32, size: usize, isSigned: bool): void;
    function fence(self: &mut Self): void;
    function call(self: &mut Self, register: u32): void;
    // An instruction that stops the program.
    function stop(self: &mut Self): void;
    // Start a function. The result is where `reserve` writes.
    function enter(self: &mut Self): usize;
    // Make room on the stack once its size is known. Returns where a large frame
    // calls the function of `probe`.
    function reserve(self: &mut Self, position: usize, size: usize): usize | null;
    function leave(self: &mut Self): void;
    // The same for a function that only needs registers 19 and 20.
    function enterSmall(self: &mut Self): void;
    function leaveSmall(self: &mut Self): void;
    // A function that moves the stack pointer and touches every page on the way.
    function probe(self: &mut Self): void;
    // Calls and addresses that are filled in later. They return the place to
    // fill in.
    function callLater(self: &mut Self): usize;
    function addressLater(self: &mut Self, to: u32, isLoaded: bool): usize;
    function textLater(self: &mut Self, to: u32): usize;
    // Fill in the distance from the start of the instruction to a text.
    function fillText(self: &mut Self, position: usize, target: usize): void;
}
