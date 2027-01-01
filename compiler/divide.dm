// Divides by constants without dividing.
//
// A processor takes much longer for a division than for a product. The upper
// half of `x * m` is the quotient `x / d`, if `m` is a little more than
// `2^bits / d`. "Little" means that the mistake stays below the next quotient
// for every `x`, which decides how many bits `m` needs.
import { Do, End, Graph, NOTHING, Type, Value } from "./graph.dm";
import { replace } from "std/memory";

const ONE: u128 = 1;

struct Divider {
    graph: &mut Graph;
    // The code of the current block, and constants for the first one.
    code: Vector<u32>;
    constants: Vector<u32>;
    // Divisions of this block with their quotients. Those without one are
    // still to come.
    known: Vector<Known>;
}

struct Known {
    value: Value;
    quotient: u32;
}

// Whether two divisions have the same quotient.
function isSame(a: Value, b: Value): bool { return a.a == b.a && a.b == b.b && a.type == b.type && a.isSigned == b.isSigned; }

// A factor and how far to shift the upper half of the product. `needsMore` is
// for factors with one bit more than a register.
struct Factor {
    number: u64;
    shift: u32;
    needsMore: bool;
}

export function replaceDivisions(graph: &mut Graph): void {
    let work = Divider { graph: graph, code: Vector.new(), constants: Vector.new(), known: Vector.new() };
    for (const n of 0..work.graph.blocks.length) {
        // Nobody waits for what comes before a failure.
        const block = &work.graph.blocks[n];
        if (block.end == End.Stop || !block.code.iterate().some((id) => isDivision(work.graph.values[*id].op))) { continue; }
        work.known.clear();
        for (const id of &work.graph.blocks[n].code) {
            const value = work.graph.values[*id];
            if (value.op == Do.Divide) { work.known.push(Known { value: value, quotient: 0 }); }
        }
        for (const id of replace(&mut work.graph.blocks[n].code, Vector.new()).intoIterator()) {
            const value = work.graph.values[id];
            if (!isDivision(value.op) || !work.divide(id, value)) { work.code.push(id); }
        }
        work.graph.blocks[n].code = replace(&mut work.code, Vector.new());
    }
    work.constants.append(&work.graph.blocks[0].code);
    work.graph.blocks[0].code = work.constants;
}

function isDivision(op: Do): bool { return op == Do.Divide || op == Do.Remainder; }

// The quotient and the remainder of a power of two. One bit follows the other,
// because not every linker has a function that divides 128 bits.
function powerOver(exponent: u32, divisor: u64): (u128, u128) {
    const wide = divisor as u128;
    let (quotient, rest): (u128, u128) = (0, ONE);
    for (const i of 0..=exponent) {
        if (i > 0) { (quotient, rest) = (quotient << 1, rest << 1); }
        if (rest >= wide) { (quotient, rest) = (quotient | 1, rest - wide); }
    }
    return (quotient, rest);
}

// Find a factor for numbers with `bits` bits. `isHalf` is for numbers of which
// one bit is the sign.
function factorFor(divisor: u64, bits: u32, isHalf: bool): Factor {
    const most = 64 - divisor.leadingZeros() as u32;
    const spare: u32 = isHalf ? 1 : 0;
    for (const shift of 0..most) {
        const (quotient, rest) = powerOver(bits + shift, divisor);
        const factor = quotient + 1;
        if (divisor as u128 - rest <= ONE << (shift + spare) as u128 && factor >> (bits - spare) as u128 == 0) {
            return Factor { number: factor as u64, shift: shift, needsMore: false };
        }
    }
    // One bit more always works.
    const shift = isHalf ? most - 1 : most;
    const (factor, rest) = powerOver(bits + shift - 1, divisor);
    const more: u128 = rest * 2 >= divisor as u128 ? 2 : 1;
    return Factor { number: truncate<u64, u128>(factor * 2 + more), shift: shift, needsMore: true };
}

extend Divider {
    private function put(self: &mut Divider, like: Value, op: Do, type: Type, a: u32, b: u32): u32 {
        const id = self.graph.create(Value { ...NOTHING, op: op, type: type, a: a, b: b, node: like.node, block: like.block });
        self.code.push(id);
        return id;
    }

    private function constant(self: &mut Divider, type: Type, number: u64): u32 {
        const own = type == Type.Short ? number & 0xFFFFFFFF : number;
        for (const id of &self.constants) {
            const value = self.graph.values[*id];
            if (value.type == type && value.number == own) { return *id; }
        }
        const id = self.graph.create(Value { ...NOTHING, op: Do.Constant, type: type, number: own });
        self.constants.push(id);
        return id;
    }

    private function shift(self: &mut Divider, like: Value, op: Do, type: Type, a: u32, count: u32): u32 {
        if (count == 0) { return a; }
        const by = self.constant(Type.Short, count as u64);
        return self.put(like, op, type, a, by);
    }

    // The upper half of a product.
    private function upper(self: &mut Divider, like: Value, a: u32, factor: u64): u32 {
        const by = self.constant(Type.Long, factor);
        const id = self.put(like, Do.MultiplyHigh, Type.Long, a, by);
        self.graph.values[id].isSigned = like.isSigned;
        return id;
    }

    private function widen(self: &mut Divider, like: Value, a: u32): u32 {
        const id = self.put(like, Do.Extend, Type.Long, a, 0);
        self.graph.values[id].size = 4;
        self.graph.values[id].isSigned = like.isSigned;
        return id;
    }

    // Returns false for divisors that stay as they are.
    private function divide(self: &mut Divider, id: u32, value: Value): bool {
        const given = self.graph.values[value.b];
        const isLong = value.type == Type.Long;
        const bits: u32 = isLong ? 64 : 32;
        const done = self.known.iterate().find((known) => known.quotient != 0 && isSame(known.value, value));
        if (done != null) {
            const quotient = done!.quotient;
            self.useQuotient(id, value, quotient);
            return true;
        }
        for (const n of 0..self.known.length) {
            if (given.op == Do.Constant || !isSame(self.known[n].value, value)) { continue; }
            // The rest needs the quotient first, which somebody asks for later.
            const quotient = value.op == Do.Divide ? id : self.put(value, Do.Divide, value.type, value.a, value.b);
            self.graph.values[quotient].isSigned = value.isSigned;
            self.known[n].quotient = quotient;
            if (value.op == Do.Divide) { return false; }
            self.useQuotient(id, value, quotient);
            return true;
        }
        if (given.op != Do.Constant) { return false; }
        const divisor = given.number;
        const isNegative = value.isSigned && (divisor >> (bits - 1) as u64 & 1) == 1;
        const size = isNegative ? (isLong ? (0 as u64).wrappingSub(divisor) : (0 as u64).wrappingSub(divisor) & 0xFFFFFFFF) : divisor;
        if (size < 2) { return false; }
        const isPower = size.isPowerOfTwo();
        if (isPower && !value.isSigned) { return false; }
        const first = self.code.length;
        let quotient = isPower ? self.shiftSigned(value, size.trailingZeros() as u32, bits)
            : isLong ? self.divideLong(value, size) : self.divideShort(value, size);
        // Another division needs the quotient before its sign changes.
        if (!isNegative) { self.known.push(Known { value: value, quotient: quotient }); }
        if (value.op == Do.Divide) {
            if (isNegative) {
                const zero = self.constant(value.type, 0);
                quotient = self.put(value, Do.Subtract, value.type, zero, quotient);
            }
        } else {
            // The sign of the divisor does not matter for the rest.
            const by = self.constant(value.type, size);
            const product = isPower ? self.shift(value, Do.ShiftLeft, value.type, quotient, size.trailingZeros() as u32) : self.put(value, Do.Multiply, value.type, quotient, by);
            quotient = self.put(value, Do.Subtract, value.type, value.a, product);
        }
        // The last instruction becomes the value that others use.
        const last = self.code.pop()!;
        assert(last == quotient && self.code.length >= first, "a division has no last instruction");
        self.graph.values[id] = self.graph.values[last];
        self.code.push(id);
        if (last != quotient || value.op != Do.Divide) { return true; }
        for (const known of self.known.iterateMut()) { if (known.quotient == last) { known.quotient = id; } }
        return true;
    }

    // Compute a division from a quotient that is there already.
    private function useQuotient(self: &mut Divider, id: u32, value: Value, quotient: u32): void {
        if (value.op == Do.Divide) {
            // Nothing but a move, which the registers usually save.
            self.graph.values[id] = Value { ...value, op: Do.Narrow, a: quotient, b: 0, isSigned: false };
        } else {
            const by = self.graph.values[value.b];
            const product = by.op == Do.Constant && by.number.isPowerOfTwo()
                ? self.shift(value, Do.ShiftLeft, value.type, quotient, by.number.trailingZeros() as u32)
                : self.put(value, Do.Multiply, value.type, quotient, value.b);
            self.graph.values[id] = Value { ...value, op: Do.Subtract, b: product, isSigned: false };
        }
        self.code.push(id);
    }

    // Shifts round down, so negative numbers need the divisor minus one more.
    private function shiftSigned(self: &mut Divider, value: Value, count: u32, bits: u32): u32 {
        const sign = count == 1 ? value.a : self.shift(value, Do.ShiftRight, value.type, value.a, bits - 1);
        const more = self.shift(value, Do.ShiftRightUnsigned, value.type, sign, bits - count);
        const sum = self.put(value, Do.Add, value.type, value.a, more);
        return self.shift(value, Do.ShiftRight, value.type, sum, count);
    }

    private function divideShort(self: &mut Divider, value: Value, divisor: u64): u32 {
        const wide = self.widen(value, value.a);
        const factor = factorFor(divisor, 32, value.isSigned);
        if (factor.needsMore && !value.isSigned) {
            // The upper half of 128 bits leaves enough space for all numbers.
            const whole = self.upper(value, wide, 0xFFFFFFFFFFFFFFFF / divisor + 1);
            return self.put(value, Do.Narrow, Type.Short, whole, 0);
        }
        const by = self.constant(Type.Long, factor.number);
        const product = self.put(value, Do.Multiply, Type.Long, wide, by);
        const shifted = self.shift(value, value.isSigned ? Do.ShiftRight : Do.ShiftRightUnsigned, Type.Long, product, 32 + factor.shift);
        const quotient = self.put(value, Do.Narrow, Type.Short, shifted, 0);
        return value.isSigned ? self.roundUp(value, quotient, 32) : quotient;
    }

    private function divideLong(self: &mut Divider, value: Value, divisor: u64): u32 {
        const factor = factorFor(divisor, 64, value.isSigned);
        if (value.isSigned) {
            let high = self.upper(value, value.a, factor.number);
            // The processor takes the factor for a negative number.
            if (factor.needsMore) { high = self.put(value, Do.Add, Type.Long, high, value.a); }
            const shifted = self.shift(value, Do.ShiftRight, Type.Long, high, factor.shift);
            return self.roundUp(value, shifted, 64);
        }
        if (!factor.needsMore) { return self.shift(value, Do.ShiftRightUnsigned, Type.Long, self.upper(value, value.a, factor.number), factor.shift); }
        const zeros = divisor.trailingZeros() as u32;
        if (zeros > 0) {
            // Without its last bits, the number leaves space for the factor.
            const shorter = self.shift(value, Do.ShiftRightUnsigned, Type.Long, value.a, zeros);
            const odd = divisor >> zeros as u64;
            const most = 64 - odd.leadingZeros() as u32;
            // The mistake can be larger, because the number has fewer bits.
            const number = (powerOver(64 + most - 1, odd).0 + 1) as u64;
            return self.shift(value, Do.ShiftRightUnsigned, Type.Long, self.upper(value, shorter, number), most - 1);
        }
        // x + high can need 65 bits, its half does not.
        const high = self.upper(value, value.a, factor.number);
        const rest = self.put(value, Do.Subtract, Type.Long, value.a, high);
        const half = self.shift(value, Do.ShiftRightUnsigned, Type.Long, rest, 1);
        const sum = self.put(value, Do.Add, Type.Long, half, high);
        return self.shift(value, Do.ShiftRightUnsigned, Type.Long, sum, factor.shift - 1);
    }

    // Add one to quotients of negative numbers, which were rounded down.
    private function roundUp(self: &mut Divider, value: Value, quotient: u32, bits: u32): u32 {
        const sign = self.shift(value, Do.ShiftRightUnsigned, value.type, value.a, bits - 1);
        return self.put(value, Do.Add, value.type, quotient, sign);
    }
}
