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

// The registers that the optimizer can use. Bit n stands for the general
// register n, and bit 32 + n for the vector register n.
export struct Bank {
    usable: u64;
    // What functions do not preserve.
    lost: u64;
    // Registers that hold arguments, which are the last choice for others.
    passing: u64;
    // Holds the function of a call through a pointer.
    callee: u32;
    // A vector register that can keep a value for a moment.
    spare: u32;
}

export enum Shift implements Equal { Left, RightUnsigned, Right, Rotate }

// The right side of an operation: a register, possibly shifted, or a constant.
export struct Second {
    register: u32;
    shift: u32;
    how: Shift;
    isConstant: bool;
    value: u64;
}

// base + (index << shift) + offset
export struct Indexed {
    base: u32;
    hasIndex: bool;
    index: u32;
    shift: u32;
    // The index is a short integer, which the access extends.
    isShort: bool;
    isSigned: bool;
    offset: i64;
}

export enum FloatChange { Root, Absolute, Floor, Ceiling, Truncate, Round }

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

    // For the optimizer. Nothing is known about the upper half of registers
    // unless an operation is long.

    function bank(self: &Self): Bank;
    // One number for all those that stand for the same register.
    function canonical(self: &Self, register: u32): u32;
    // What an operation can have on its right side.
    function takesConstant(self: &Self, operation: Operation, value: u64, isLong: bool): bool;
    function takesShift(self: &Self, operation: Operation, how: Shift, count: u32): bool;
    // Whether an access to some bytes can add an index itself.
    function takesIndex(self: &Self, size: usize, shift: u32, isShort: bool, offset: u64): bool;
    function hasMultiplyAdd(self: &Self): bool;
    // Registers that an operation changes besides its result. The first ones
    // also have to differ from its operands, and the last ones from the result.
    function changes(self: &Self, work: Work): Changes;
    function setConstant(self: &mut Self, to: u32, value: u64, isLong: bool): void;
    function calculate(self: &mut Self, operation: Operation, to: u32, left: u32, right: Second, isLong: bool): void;
    function calculateChecked(self: &mut Self, operation: Operation, to: u32, left: u32, right: Second, size: usize, isSigned: bool): Condition;
    // other + left * right, or other - left * right
    function multiplyAdd(self: &mut Self, to: u32, left: u32, right: u32, other: u32, isSubtraction: bool, isLong: bool): void;
    function multiplyUpper(self: &mut Self, to: u32, left: u32, right: u32, isSigned: bool): void;
    function divideBy(self: &mut Self, to: u32, left: u32, right: u32, isSigned: bool, isLong: bool, isRemainder: bool): void;
    function compareWith(self: &mut Self, left: u32, right: Second, isLong: bool): void;
    function extendTo(self: &mut Self, to: u32, from: u32, size: usize, isSigned: bool, isLong: bool): void;
    function choose(self: &mut Self, to: u32, condition: Condition, yes: u32, no: u32, isFloat: bool, isLong: bool): void;
    function jumpIfNothing(self: &mut Self, register: u32, isLong: bool, label: u32): void;
    function jumpIfSomething(self: &mut Self, register: u32, isLong: bool, label: u32): void;
    function loadIndexed(self: &mut Self, to: u32, from: Indexed, size: usize, isSigned: bool, isFloat: bool): void;
    function storeIndexed(self: &mut Self, from: u32, to: Indexed, size: usize, isFloat: bool): void;
    function countBitsOf(self: &mut Self, what: BitCount, to: u32, from: u32, size: usize): void;
    // Turn the order of the lower bytes around, and fill the others with zeros.
    function swapBytes(self: &mut Self, to: u32, from: u32, size: usize): void;
    // to = from + 1 if the condition holds, and to = from otherwise, for processors
    // with `takesBits`.
    function increment(self: &mut Self, to: u32, from: u32, condition: Condition, isLong: bool): void;
    function rotateRight(self: &mut Self, to: u32, from: u32, count: u32, isLong: bool): void;
    // Whether there is an instruction that takes bits out of a number.
    function takesBits(self: &Self): bool;
    function takeBits(self: &mut Self, to: u32, from: u32, first: u32, count: u32, isLong: bool): void;
    function changeFloat(self: &mut Self, change: FloatChange, to: u32, from: u32, isSingle: bool): void;
    function setFloat(self: &mut Self, to: u32, bits: u64, isSingle: bool): void;
    function integerToFloat(self: &mut Self, to: u32, from: u32, isSigned: bool, isLong: bool, toSingle: bool): void;
    function floatToBits(self: &mut Self, to: u32, from: u32, isSingle: bool): void;
    // Start a function whose frame has a known size. Returns where a large one
    // calls the function of `probe`.
    function enterFrame(self: &mut Self, size: usize): usize | null;
    // Fill the space before a function.
    function alignCode(self: &mut Self): void;
    // Return from a function that has no frame.
    function leaveDirectly(self: &mut Self): void;
    // Whether accesses to memory next to each other can become one instruction.
    function joinAccesses(self: &mut Self, isOn: bool): void;
    // Nothing may change the instructions so far.
    function settle(self: &mut Self): void;
    // Load or store two registers of the same kind that are next to each other
    // in memory. Returns false without doing anything if it takes two
    // instructions anyway.
    function movePair(self: &mut Self, first: u32, second: u32, place: Address, isLoad: bool): bool;
    // Take `size` bytes of the stack and store two registers there, or load
    // them and give the bytes back.
    function pushPair(self: &mut Self, first: u32, second: u32, size: usize, isLoad: bool): void;
    // Whether that takes one instruction.
    function canPush(self: &Self, first: u32, second: u32, size: usize): bool;
    // Return from a function whose frame is back at its start.
    function leavePlain(self: &mut Self): void;
    // Vectors with 16 bytes that hold numbers of `size` bytes.
    function hasLanes(self: &Self, work: LaneWork, size: usize): bool;
    function calculateLanes(self: &mut Self, work: LaneWork, to: u32, left: u32, right: u32, size: usize): void;
    // Shift every number by the same count from a general register.
    function shiftLanes(self: &mut Self, to: u32, from: u32, count: u32, size: usize, isLeft: bool, isSigned: bool): void;
    // Put a number into every place of a vector.
    function spread(self: &mut Self, to: u32, from: u32, size: usize, isFloat: bool): void;
    // A vector of floats that starts with two of them, and one of these two.
    function joinLanes(self: &mut Self, to: u32, first: u32, second: u32, size: usize): void;
    function takeLane(self: &mut Self, to: u32, from: u32, place: u32, size: usize): void;
    // The bits of one vector where the mask has some, and of the other elsewhere.
    function chooseLanes(self: &mut Self, to: u32, mask: u32, yes: u32, no: u32): void;
    // Whether there are lanes with all bits, if the others have none.
    function anyLane(self: &mut Self, to: u32, from: u32): void;
    function canShiftLanes(self: &Self, size: usize, isSigned: bool): bool;
    // Add neighbors to numbers with twice the size, until they have enough bytes.
    function sumPairs(self: &mut Self, to: u32, from: u32, size: usize, wanted: usize, isSigned: bool): void;
    function canSumPairs(self: &Self, size: usize, isSigned: bool): bool;
    // Whether `sumLanes` only finds the smallest or largest number of two halves
    // that have theirs at the start.
    function needsHalves(self: &Self): bool;
    // Add all numbers of a vector with 4 or 8 bytes, or the first two floats.
    function sumLanes(self: &mut Self, to: u32, from: u32, size: usize, work: LaneWork): void;
    // Make the stack ready for a call in a function without a frame.
    function alignStack(self: &mut Self): void;
}

// What an instruction does with every number in two vector registers.
export enum LaneWork implements Equal { Add, Subtract, Multiply, And, Or, Xor, FloatAdd, FloatSubtract, FloatMultiply, FloatDivide,
    // The lower halves of numbers with 8 bytes, to a product with 8 bytes
    MultiplyWide,
    // All bits of a number are set if it is true.
    Equal, Less, LessUnsigned, FloatEqual, FloatLess, FloatAtMost,
    Minimum, Maximum, MinimumUnsigned, MaximumUnsigned }

// Work that needs certain registers.
export enum Work { None, Shift, Divide, MultiplyUpper, MultiplyCheckedLong, CountOnes, LargeCopy, LargeClear, Atomic, UnsignedToFloat }

export struct Changes {
    early: u64;
    during: u64;
    late: u64;
}

export const NO_CHANGES: Changes = Changes { early: 0, during: 0, late: 0 };
