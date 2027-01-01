import { Chunks, MutableIterator, SliceIterator, Windows } from "./iterators.dm";
import { Clone, Display, Equal, Hashable, Ordered } from "./interfaces.dm";
import { copyOf, maxValue, mutSliceFrom, panic, pointerAdd, pointerRead, pointerWrite, typeName } from "./intrinsics.dm";
import { allocate, moveElements, release } from "../memory.dm";
import { String } from "../string.dm";
import { Vector } from "../vector.dm";

export const sliceMarker = 0;

extend<T> []T {
    function isEmpty(self: []T): bool {
        return self.length == 0;
    }

    function get(self: []T, index: usize): (&T) | null {
        if (index >= self.length) { return null; }
        return &self[index];
    }

    function first(self: []T): (&T) | null {
        return self.get(0);
    }

    function last(self: []T): (&T) | null {
        return self.length == 0 ? null : self.get(self.length - 1);
    }

    // Offset of the first element equal to a value.
    function indexOf<Q = T>(self: []T, value: &Q): usize | null {
        for (const i of 0..self.length) {
            if (self[i] == *value) { return i; }
        }
        return null;
    }

    function contains<Q = T>(self: []T, value: &Q): bool {
        return self.indexOf(value) != null;
    }

    // Copy the elements into a new vector.
    function toVector(self: []T): Vector<T> {
        return Vector<T>.from(self);
    }

    // Iterate lazily over references to the items.
    function iterate(self: []T): SliceIterator<T> {
        return SliceIterator<T> { items: self };
    }

    function forEach(self: []T, visit: (&T) => void): void {
        for (const i of 0..self.length) { visit(&self[i]); }
    }

    function map<U>(self: []T, change: (&T) => U): Vector<U> {
        let out = Vector<U>.withCapacity(self.length);
        for (const i of 0..self.length) { out.push(change(&self[i])); }
        return out;
    }

    function reduce<U>(self: []T, start: U, combine: (U, &T) => U): U {
        let value = start;
        for (const i of 0..self.length) { value = combine(value, &self[i]); }
        return value;
    }

    function some(self: []T, test: (&T) => bool): bool {
        for (const i of 0..self.length) {
            if (test(&self[i])) { return true; }
        }
        return false;
    }

    function every(self: []T, test: (&T) => bool): bool {
        for (const i of 0..self.length) {
            if (!test(&self[i])) { return false; }
        }
        return true;
    }

    // The first element that passes a test.
    function find(self: []T, test: (&T) => bool): (&T) | null {
        const at = self.findIndex(test);
        return at == null ? null : self.get(at!);
    }

    // Offset of the first element that passes a test.
    function findIndex(self: []T, test: (&T) => bool): usize | null {
        for (const i of 0..self.length) {
            if (test(&self[i])) { return i; }
        }
        return null;
    }

    function startsWith(self: []T, prefix: []T): bool {
        return self.length >= prefix.length && self[..prefix.length] == prefix;
    }

    function endsWith(self: []T, suffix: []T): bool {
        return self.length >= suffix.length && self[self.length - suffix.length..] == suffix;
    }

    // The smallest and largest element. The first one wins a tie.
    function min(self: []T): (&T) | null {
        return self.minBy((left, right) => left.compare(right));
    }

    function max(self: []T): (&T) | null {
        return self.minBy((left, right) => right.compare(left));
    }

    // The element that comes first in the order of a comparison.
    function minBy(self: []T, compare: (&T, &T) => i32): (&T) | null {
        if (self.length == 0) { return null; }
        let best: usize = 0;
        for (const i of 1..self.length) {
            if (compare(&self[i], &self[best]) < 0) { best = i; }
        }
        return &self[best];
    }

    // The element that comes last in the order of a comparison.
    function maxBy(self: []T, compare: (&T, &T) => i32): (&T) | null {
        return self.minBy((left, right) => compare(right, left));
    }

    // The element for which a function returns the smallest or largest value.
    function minByKey<K>(self: []T, key: (&T) => K): (&T) | null {
        return self.minBy((left, right) => key(left).compare(&key(right)));
    }

    function maxByKey<K>(self: []T, key: (&T) => K): (&T) | null {
        return self.minBy((left, right) => key(right).compare(&key(left)));
    }

    // Add numbers. The sum of nothing is zero.
    @caller
    function sum(self: []T): T {
        let total = 0 as T;
        for (const i of 0..self.length) { total += self[i]; }
        return total;
    }

    // Consecutive pieces of a length. The last one can be shorter.
    @caller
    function chunks(self: []T, size: usize): Chunks<T> {
        assert(size > 0, "chunks must not be empty");
        return Chunks<T> { items: self, size: size };
    }

    // Every piece of a length, each one element after the last.
    @caller
    function windows(self: []T, size: usize): Windows<T> {
        assert(size > 0, "windows must not be empty");
        return Windows<T> { items: self, size: size };
    }

    // Index of a match in a slice ordered by the same comparison.
    function binarySearch(self: []T, compare: (&T) => i32): usize | null {
        let low: usize = 0;
        let high = self.length;
        while (low < high) {
            const middle = low + (high - low) / 2;
            const order = compare(&self[middle]);
            if (order == 0) { return middle; }
            if (order < 0) { low = middle + 1; } else { high = middle; }
        }
        return null;
    }

    // Join displayed elements with a separator.
    function join(self: []T, separator: str): String {
        let out = String.new();
        for (const i of 0..self.length) {
            if (i != 0) { out.push(separator); }
            self[i].format(&mut out);
        }
        return out;
    }
}

extend<T extends Clone> []T {
    // Clones of the items that pass a test. `iterate().filter(...)` visits
    // them without cloning.
    function filter(self: []T, keep: (&T) => bool): Vector<T> {
        let out = Vector<T>.new();
        for (const i of 0..self.length) {
            if (keep(&self[i])) { out.push(copyOf(&self[i])); }
        }
        return out;
    }
}

extend<T extends Display> []T implements Display {
    function format(self: &[]T, out: &mut String): void {
        const items = *self;
        out.push("[");
        for (const i of 0..items.length) {
            if (i != 0) { out.push(", "); }
            items[i].format(out);
        }
        out.push("]");
    }
}

extend<T extends Equal> []T implements Equal {
    function equals(self: &[]T, other: &[]T): bool {
        const left = *self;
        const right = *other;
        if (left.length != right.length) { return false; }
        for (const i of 0..left.length) {
            if (left[i] != right[i]) { return false; }
        }
        return true;
    }
}

extend<T extends Hashable> []T implements Hashable {
    function hash(self: &[]T, seed: u64): u64 {
        const items = *self;
        let hash = items.length.hash(seed);
        for (const i of 0..items.length) { hash = items[i].hash(hash); }
        return hash;
    }
}

// The first difference decides, and a list comes before a longer one that
// starts with it.
extend<T extends Ordered> []T implements Ordered {
    function compare(self: &[]T, other: &[]T): i32 {
        const left = *self;
        const right = *other;
        for (const i of 0..left.length.min(right.length)) {
            const order = left[i].compare(&right[i]);
            if (order != 0) { return order; }
        }
        return left.length.compare(&right.length);
    }
}

// Arrays of any length do what slices do.
extend<T extends Ordered> [T; _] implements Ordered {
    function compare(self: &Self, other: &Self): i32 {
        const items = other[..];
        return self[..].compare(&items);
    }
}

extend<T extends Clone> [T; _] implements Clone {
    function clone(self: &Self): Self {
        unsafe {
            // The copies of the bytes are never used as values.
            let out = pointerRead(self as *const Self);
            for (const i of 0..self.length) { pointerWrite(&mut out[i] as *mut T, copyOf(&self[i])); }
            return out;
        }
    }
}

extend<T extends Display> [T; _] implements Display {
    function format(self: &Self, out: &mut String): void {
        self[..].format(out);
    }
}

extend<T extends Hashable> [T; _] implements Hashable {
    function hash(self: &Self, seed: u64): u64 {
        return self[..].hash(seed);
    }
}

extend<T extends Equal> [T; _] implements Equal {
    function equals(self: &Self, other: &Self): bool {
        const items = other[..];
        return self[..].equals(&items);
    }
}

extend<T> []mut T {
    // Iterate lazily over references that can change the items, for example
    // to find one: `users.iterateMut().find((user) => user.id == id)`.
    function iterateMut(self: []mut T): MutableIterator<T> {
        return MutableIterator<T> { items: self };
    }

    // References that can change one item.
    function getMut(self: []mut T, index: usize): (&mut T) | null {
        if (index >= self.length) { return null; }
        return &mut self[index];
    }

    function firstMut(self: []mut T): (&mut T) | null {
        return self.getMut(0);
    }

    function lastMut(self: []mut T): (&mut T) | null {
        if (self.length == 0) { return null; }
        return self.getMut(self.length - 1);
    }

    @caller
    function swap(self: []mut T, left: usize, right: usize): void {
        if (left >= self.length || right >= self.length) { panic("slice swap out of bounds"); }
        unsafe {
            const first = pointerAdd(self.pointer, left);
            const second = pointerAdd(self.pointer, right);
            const value = pointerRead(first);
            pointerWrite(first, pointerRead(second));
            pointerWrite(second, value);
        }
    }

    function reverse(self: []mut T): void {
        const count = self.length;
        for (const i of 0..count / 2) { self.swap(i, count - 1 - i); }
    }

    function fill(self: []mut T, value: T): void {
        for (const i of 0..self.length) { self[i] = value; }
    }

    // Copy elements from a slice of the same length.
    @caller
    function copyFrom(self: []mut T, source: []T): void {
        assert(self.length == source.length, "slice lengths differ");
        for (const i of 0..self.length) { self[i] = source[i]; }
    }

    // Stable sort by a comparison that returns a negative, zero, or positive
    // result. Allocates scratch space for all elements.
    function sortBy(self: []mut T, compare: (&T, &T) => i32): void {
        const count = self.length;
        if (count <= 32) { return self.mergeBy(compare); }
        // Many lists are in order already, or backwards.
        let at: usize = 1;
        while (at < count && compare(&self[at], &self[at - 1]) >= 0) { at += 1; }
        if (at == count) { return; }
        if (at == 1) {
            while (at < count && compare(&self[at], &self[at - 1]) < 0) { at += 1; }
            if (at == count) { return self.reverse(); }
        }
        unsafe {
            const scratch = allocate<T>(count);
            self.divideBy(scratch, 2 * (64 - (count as u64).leadingZeros()), compare);
            release(scratch, count);
        }
    }

    // Quicksort that is stable, because it divides the elements into the
    // scratch space. After too many bad divisions, the merge sort continues.
    private unsafe function divideBy(self: []mut T, scratch: *mut T, depth: u32, compare: (&T, &T) => i32): void {
        let rest = self;
        let left = depth;
        while (rest.length > 24) {
            if (left == 0) { return rest.mergeBy(compare); }
            left -= 1;
            const count = rest.length;
            const pivot = rest.middleOf(compare);
            let smaller = rest.partition(scratch, pivot, false, compare);
            if (smaller == 0) {
                // The pivot is the smallest, so all that equal it are done.
                smaller = rest.partition(scratch, pivot, true, compare);
            } else {
                mutSliceFrom(rest.pointer, smaller).divideBy(scratch, left, compare);
            }
            rest = mutSliceFrom(pointerAdd(rest.pointer, smaller), count - smaller);
        }
        rest.mergeBy(compare);
    }

    // An element that is probably close to the middle.
    private function middleOf(self: []mut T, compare: (&T, &T) => i32): usize {
        const median = (a: usize, b: usize, c: usize): usize => {
            const isRising = compare(&self[a], &self[b]) < 0;
            if ((compare(&self[b], &self[c]) < 0) == isRising) { return b; }
            return (compare(&self[a], &self[c]) < 0) == isRising ? c : a;
        };
        const step = self.length / 8;
        const middle = median(step, step * 4, step * 7);
        if (self.length < 128) { return middle; }
        return median(median(step - 1, step * 4 - 1, step * 7 - 1), middle, median(step + 1, step * 4 + 1, step * 7 + 1));
    }

    // Move the elements below a pivot to the front and return their number.
    // Both parts keep their order.
    private unsafe function partition(self: []mut T, scratch: *mut T, pivot: usize, withEqual: bool, compare: (&T, &T) => i32): usize {
        const (base, count) = (self.pointer, self.length);
        const middle = &*pointerAdd(base, pivot);
        const limit: i32 = withEqual ? 1 : 0;
        const last = count.wrappingSub(1);
        let left: usize = 0;
        // The upper part fills the scratch space from its end. Only the place
        // depends on the comparison, so there is nothing to predict.
        for (const i of 0..count) {
            const item = pointerAdd(base, i);
            const goesLeft = compare(&*item, middle) < limit;
            const above: usize = goesLeft ? 0 : last.wrappingSub(i);
            pointerWrite(pointerAdd(scratch, left.wrappingAdd(above)), pointerRead(item));
            left = left.wrappingAdd(goesLeft as usize);
        }
        moveElements(base, scratch, left);
        for (const i of left..count) { pointerWrite(pointerAdd(base, i), pointerRead(pointerAdd(scratch, last.wrappingSub(i.wrappingSub(left))))); }
        return left;
    }

    // Stable, and never slower than a fixed number of comparisons.
    private function mergeBy(self: []mut T, compare: (&T, &T) => i32): void {
        const count = self.length;
        if (count < 2) { return; }
        if (count <= 16) {
            // Move each element to its place among those before it.
            for (const i of 1..count) {
                if (compare(&self[i], &self[i - 1]) >= 0) { continue; }
                unsafe {
                    const base = self.pointer;
                    const value = pointerRead(pointerAdd(base, i));
                    let at = i;
                    while (at > 0 && compare(&value, &*pointerAdd(base, at - 1)) < 0) {
                        pointerWrite(pointerAdd(base, at), pointerRead(pointerAdd(base, at - 1)));
                        at -= 1;
                    }
                    pointerWrite(pointerAdd(base, at), value);
                }
            }
            return;
        }
        const middle = count / 2;
        unsafe {
            const base = self.pointer;
            mutSliceFrom(base, middle).mergeBy(compare);
            mutSliceFrom(pointerAdd(base, middle), count - middle).mergeBy(compare);
            if (compare(&self[middle], &self[middle - 1]) >= 0) { return; }
            const scratch = allocate<T>(middle);
            moveElements(scratch, base, middle);
            let left: usize = 0;
            let right = middle;
            let to: usize = 0;
            // The choice moves places and not the program, because nobody can
            // predict it.
            while (left < middle && right < count) {
                const (first, second) = (pointerAdd(scratch, left), pointerAdd(base, right));
                const takesRight = compare(&*second, &*first) < 0;
                pointerWrite(pointerAdd(base, to), pointerRead(takesRight ? second : first));
                right = right.wrappingAdd(takesRight as usize);
                left = left.wrappingAdd(!takesRight as usize);
                to = to.wrappingAdd(1);
            }
            moveElements(pointerAdd(base, to), pointerAdd(scratch, left), middle - left);
            release(scratch, middle);
        }
    }

    // Stable sort by what a function returns for each element.
    function sortByKey<K>(self: []mut T, key: (&T) => K): void {
        self.sortBy((left, right) => key(left).compare(&key(right)));
    }

    // Sort elements that implement Ordered.
    function sort(self: []mut T): void {
        // Integers of a long list are sorted by their bytes, without comparing.
        if (self.length >= 512 && self.length as u64 <= maxValue<u32>() as u64) {
            const pointer = self.pointer;
            const name = typeName<T>();
            // The size of `usize` depends on the system.
            const isWord = name == "usize" && sizeOf<T>() == 8;
            const isHalf = name == "usize" && !isWord;
            if (name == "u64" || name == "i64" || isWord) {
                return unsafe { sortWords(pointer as *mut u64, self.length, name == "i64" ? 1 << 63 : 0) };
            }
            if (name == "u32" || name == "i32" || isHalf) { return unsafe { sortHalves(pointer as *mut u32, self.length, name == "i32" ? 1 << 31 : 0) }; }
        }
        self.sortBy((left, right) => left.compare(right));
    }
}

// Sort numbers by one byte after the other, beginning with the lowest. `sign`
// is the bit that makes negative numbers come first.
unsafe function sortWords(items: *mut u64, count: usize, sign: u64): void {
    let counts: [[u32; 256]; 8] = [[0; 256]; 8];
    let isSorted = true;
    let last: u64 = 0;
    for (const i of 0..count) {
        const value = *pointerAdd(items, i) ^ sign;
        isSorted = isSorted && value >= last;
        last = value;
        for (const digit of 0..8) { counts[digit][(value >> (digit * 8)) & 255] += 1; }
    }
    if (isSorted) { return; }
    const scratch = allocate<u64>(count);
    let (from, to) = (items, scratch);
    for (const digit of 0..8) {
        const shift = digit * 8;
        const places = &mut counts[digit];
        // Often all numbers have the same upper bytes.
        if (places[((*from ^ sign) >> shift) & 255] as usize == count) { continue; }
        let sum: u32 = 0;
        for (const i of 0..256) {
            const next = sum + places[i];
            places[i] = sum;
            sum = next;
        }
        for (const i of 0..count) {
            const value = *pointerAdd(from, i);
            const place = &mut places[((value ^ sign) >> shift) & 255];
            *pointerAdd(to, *place as usize) = value;
            *place = place.wrappingAdd(1);
        }
        (from, to) = (to, from);
    }
    if (from != items) { moveElements(items, from, count); }
    release(scratch, count);
}

unsafe function sortHalves(items: *mut u32, count: usize, sign: u32): void {
    let counts: [[u32; 256]; 4] = [[0; 256]; 4];
    let isSorted = true;
    let last: u32 = 0;
    for (const i of 0..count) {
        const value = *pointerAdd(items, i) ^ sign;
        isSorted = isSorted && value >= last;
        last = value;
        for (const digit of 0..4) { counts[digit][(value >> (digit * 8)) & 255] += 1; }
    }
    if (isSorted) { return; }
    const scratch = allocate<u32>(count);
    let (from, to) = (items, scratch);
    for (const digit of 0..4) {
        const shift = digit * 8;
        const places = &mut counts[digit];
        // Often all numbers have the same upper bytes.
        if (places[((*from ^ sign) >> shift) & 255] as usize == count) { continue; }
        let sum: u32 = 0;
        for (const i of 0..256) {
            const next = sum + places[i];
            places[i] = sum;
            sum = next;
        }
        for (const i of 0..count) {
            const value = *pointerAdd(from, i);
            const place = &mut places[((value ^ sign) >> shift) & 255];
            *pointerAdd(to, *place as usize) = value;
            *place = place.wrappingAdd(1);
        }
        (from, to) = (to, from);
    }
    if (from != items) { moveElements(items, from, count); }
    release(scratch, count);
}
