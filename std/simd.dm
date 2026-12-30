// Vectors of numbers that the processor computes in one step.
//
// `simd<T, N>` holds N lanes of an integer or floating-point type. Operators
// work on all lanes. The lanes of integer vectors wrap around on overflow,
// unlike single integers, because processors cannot check lanes one by one.
import {
    bitCast, pointerAdd, pointerRead, pointerWrite, simdAnd, simdAtMost, simdEqual, simdLess, simdNot, simdOr, simdSelect,
    simdShiftLeft, simdShiftRight, simdSplat,
} from "./core/intrinsics.dm";

// Lanes chosen by a comparison.
export struct Mask<V> implements Clone {
    // All bits of a lane are equal.
    private lanes: V;

    function select(self: Mask<V>, chosen: V, other: V): V {
        return simdSelect(self.lanes, chosen, other);
    }

    function and(self: Mask<V>, other: Mask<V>): Mask<V> {
        return Mask<V> { lanes: simdAnd(self.lanes, other.lanes) };
    }

    function or(self: Mask<V>, other: Mask<V>): Mask<V> {
        return Mask<V> { lanes: simdOr(self.lanes, other.lanes) };
    }

    function not(self: Mask<V>): Mask<V> {
        return Mask<V> { lanes: simdNot(self.lanes) };
    }

    function any(self: &Mask<V>): bool {
        const size = sizeOf<V>();
        const start = &self.lanes as *const V;
        let found: u64 = 0;
        if (size < 8) {
            for (const i of 0..size) { found |= unsafe { *pointerAdd(start as *mut u8, i) } as u64; }
            return found != 0;
        }
        // Read whole words. Every vector of this size consists of them.
        for (const i of 0..size / 8) {
            const word = unsafe { pointerRead(pointerAdd(start as *mut u8, i * 8) as *const [u8; 8]) };
            found |= unsafe { bitCast<[u8; 8], u64>(word) };
        }
        return found != 0;
    }

    function all(self: &Mask<V>): bool {
        return !(Mask<V> { lanes: simdNot(self.lanes) }).any();
    }
}

extend<V extends Simd<T>, T> Mask<V> {
    // Whether a lane is chosen.
    @caller
    function lane(self: &Mask<V>, index: usize): bool {
        assert(index < sizeOf<V>() / sizeOf<T>(), "lane is out of range");
        return unsafe { *pointerAdd(&self.lanes as *const V as *mut u8, index * sizeOf<T>()) } != 0;
    }

    // Number of chosen lanes.
    function count(self: &Mask<V>): usize {
        let total: usize = 0;
        for (const i of 0..sizeOf<V>() / sizeOf<T>()) {
            if (self.lane(i)) { total += 1; }
        }
        return total;
    }

    // Position of the first chosen lane.
    function first(self: &Mask<V>): usize | null {
        for (const i of 0..sizeOf<V>() / sizeOf<T>()) {
            if (self.lane(i)) { return i; }
        }
        return null;
    }
}

extend<V extends Simd<T>, T> V implements Display, Equal {
    // Number of lanes.
    function laneCount(): usize {
        return sizeOf<V>() / sizeOf<T>();
    }

    // The same number in every lane.
    function splat(value: T): V {
        return simdSplat<V, T>(value);
    }

    // One number for each lane.
    @caller
    function from(items: []T): V {
        assert(items.length == sizeOf<V>() / sizeOf<T>(), "expected one number for each lane");
        return V.load(items);
    }

    // Read the first numbers of a slice, which must fill all lanes.
    @caller
    function load(items: []T): V {
        assert(items.length >= sizeOf<V>() / sizeOf<T>(), "too few numbers for the lanes");
        return unsafe { pointerRead(items.pointer as *const V) };
    }

    // Write all lanes to the start of a slice.
    @caller
    function store(self: V, out: []mut T): void {
        assert(out.length >= sizeOf<V>() / sizeOf<T>(), "too little room for the lanes");
        unsafe { pointerWrite(out.pointer as *mut V, self); }
    }

    @caller
    function lane(self: &V, index: usize): T {
        assert(index < sizeOf<V>() / sizeOf<T>(), "lane is out of range");
        return unsafe { pointerRead(pointerAdd(self as *const V as *mut T, index)) };
    }

    // A copy with one lane replaced.
    @caller
    function withLane(self: V, index: usize, value: T): V {
        assert(index < sizeOf<V>() / sizeOf<T>(), "lane is out of range");
        let out = self;
        unsafe { pointerWrite(pointerAdd(&mut out as *mut V as *mut T, index), value); }
        return out;
    }

    function format(self: &V, out: &mut String): void {
        out.push("[");
        for (const i of 0..V.laneCount()) {
            if (i > 0) { out.push(", "); }
            self.lane(i).format(out);
        }
        out.push("]");
    }

    function equals(self: &V, other: &V): bool {
        return Mask<V> { lanes: simdEqual(*self, *other) }.all();
    }

    // Comparisons of each lane

    function equalTo(self: V, other: V): Mask<V> {
        return Mask<V> { lanes: simdEqual(self, other) };
    }

    function lessThan(self: V, other: V): Mask<V> {
        return Mask<V> { lanes: simdLess(self, other) };
    }

    function atMost(self: V, other: V): Mask<V> {
        return Mask<V> { lanes: simdAtMost(self, other) };
    }

    function greaterThan(self: V, other: V): Mask<V> {
        return Mask<V> { lanes: simdLess(other, self) };
    }

    function atLeast(self: V, other: V): Mask<V> {
        return Mask<V> { lanes: simdAtMost(other, self) };
    }

    function min(self: V, other: V): V {
        return simdSelect(simdLess(other, self), other, self);
    }

    function max(self: V, other: V): V {
        return simdSelect(simdLess(self, other), other, self);
    }

    function clamp(self: V, low: V, high: V): V {
        return self.max(low).min(high);
    }

    // Apply a function to each lane.
    function map(self: V, change: (T) => T): V {
        let out = self;
        for (const i of 0..V.laneCount()) { out = out.withLane(i, change(self.lane(i))); }
        return out;
    }

    // Combine all lanes, starting with the first.
    function reduce(self: V, combine: (T, T) => T): T {
        let result = self.lane(0);
        for (const i of 1..V.laneCount()) { result = combine(result, self.lane(i)); }
        return result;
    }

    // Sum of all lanes. Integers trap on overflow.
    function sum(self: V): T {
        let result = self.lane(0);
        for (const i of 1..V.laneCount()) { result += self.lane(i); }
        return result;
    }

    // The smallest lane.
    function minLane(self: V): T {
        return self.reduce((a, b) => b < a ? b : a);
    }

    // The largest lane.
    function maxLane(self: V): T {
        return self.reduce((a, b) => a < b ? b : a);
    }

    // The lanes from last to first.
    function reverse(self: V): V {
        let out = self;
        const last = V.laneCount() - 1;
        for (const i of 0..last + 1) { out = out.withLane(i, self.lane(last - i)); }
        return out;
    }

    // Convert each lane like `as` does.
    @caller
    function convert<W extends Simd<U>, U>(self: V): W {
        assert(W.laneCount() == V.laneCount(), "both vectors need the same number of lanes");
        let out = simdSplat<W, U>(self.lane(0) as U);
        for (const i of 1..V.laneCount()) { out = out.withLane(i, self.lane(i) as U); }
        return out;
    }
}

extend<V extends Simd<T>, T extends Integer> V {
    // Shift each lane. The count must be smaller than the width of a lane.
    @caller
    function shiftLeft(self: V, count: u32): V {
        assert(count < sizeOf<T>() as u32 * 8, "shift count is out of range");
        return simdShiftLeft(self, count);
    }

    // Signed lanes keep their sign.
    @caller
    function shiftRight(self: V, count: u32): V {
        assert(count < sizeOf<T>() as u32 * 8, "shift count is out of range");
        return simdShiftRight(self, count);
    }

    // Sum of all lanes that wraps around.
    function wrappingSum(self: V): T {
        return self.reduce((a, b) => a.wrappingAdd(b));
    }
}

extend<V extends Simd<T>, T extends Float> V {
    function abs(self: V): V {
        // Clearing the sign also turns -0.0 into 0.0.
        return self.map((lane) => lane.abs());
    }

    function sqrt(self: V): V {
        return self.map((lane) => lane.sqrt());
    }

    // Sum of the products of matching lanes.
    function dot(self: V, other: V): T {
        return (self * other).sum();
    }
}
