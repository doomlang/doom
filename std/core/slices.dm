import { Chunks, SliceIterator, Windows } from "./iterators.dm";
import { Display, Equal, Hashable, Ordered } from "./interfaces.dm";
import { mutSliceFrom, panic, pointerAdd, pointerRead, pointerWrite, sliceFrom } from "./intrinsics.dm";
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
    function indexOf(self: []T, value: &T): usize | null {
        for (const i of 0..self.length) {
            if (self[i] == *value) { return i; }
        }
        return null;
    }

    function contains(self: []T, value: &T): bool {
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
            if (keep(&self[i])) { out.push(self[i].clone()); }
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

// Arrays of any length do what slices do.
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
        return self[..].equals(&other[..]);
    }
}

extend<T> []mut T {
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
    // result. Allocates scratch space for half of the elements.
    function sortBy(self: []mut T, compare: (&T, &T) => i32): void {
        const count = self.length;
        if (count < 2) { return; }
        if (count <= 16) {
            for (const i of 1..count) {
                let at = i;
                while (at > 0 && compare(&self[at], &self[at - 1]) < 0) {
                    self.swap(at, at - 1);
                    at -= 1;
                }
            }
            return;
        }
        const middle = count / 2;
        unsafe {
            const base = self.pointer;
            mutSliceFrom(base, middle).sortBy(compare);
            mutSliceFrom(pointerAdd(base, middle), count - middle).sortBy(compare);
            if (compare(&self[middle], &self[middle - 1]) >= 0) { return; }
            const scratch = allocate<T>(middle);
            moveElements(scratch, base, middle);
            let left: usize = 0;
            let right = middle;
            let to: usize = 0;
            while (left < middle) {
                const takeRight = right < count
                    && compare(&*pointerAdd(base, right), &*pointerAdd(scratch, left)) < 0;
                if (takeRight) {
                    pointerWrite(pointerAdd(base, to), pointerRead(pointerAdd(base, right)));
                    right += 1;
                } else {
                    pointerWrite(pointerAdd(base, to), pointerRead(pointerAdd(scratch, left)));
                    left += 1;
                }
                to += 1;
            }
            release(scratch, middle);
        }
    }

    // Stable sort by what a function returns for each element.
    function sortByKey<K>(self: []mut T, key: (&T) => K): void {
        self.sortBy((left, right) => key(left).compare(&key(right)));
    }

    // Sort elements that implement Ordered.
    function sort(self: []mut T): void {
        self.sortBy((left, right) => left.compare(right));
    }
}
