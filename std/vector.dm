// Growable arrays.
import {
    alignOf, copyOf, dropInPlace, mutSliceFrom, needsDrop, panic, pointerAdd, pointerRead, pointerWrite, sliceFrom,
} from "./core/intrinsics.dm";
import { moveElements, reallocate, release } from "./memory.dm";
import { Clone, Display, Equal, Hashable, Iterator, Ordered } from "./core/interfaces.dm";
import { String } from "./string.dm";

// A growable array that owns its elements.
export struct Vector<T> implements Clone {
    private data: *mut T;
    readonly length: usize;
    readonly capacity: usize;

    function new(): Vector<T> {
        return Vector<T> { data: alignOf<T>() as *mut T, length: 0, capacity: 0 };
    }

    function withCapacity(capacity: usize): Vector<T> {
        let vector = Vector<T>.new();
        vector.reserve(capacity);
        return vector;
    }

    // Move the elements of an array into a vector, as in `Vector.of([a, b])`.
    // `from` copies them instead, and takes any slice.
    function of<const N: usize>(items: [T; N]): Vector<T> {
        // An empty array still has a size on some systems, but the vector has no memory.
        if (N == 0) { return Vector.new(); }
        let vector = Vector<T>.withCapacity(N);
        unsafe { pointerWrite(vector.data as *mut [T; N], items); }
        vector.length = N;
        return vector;
    }

    // As many copies of a value as wanted, such as `Vector.filled(0.0, rows * columns)`.
    // `[0.0; 64]` is an array, whose length is known while compiling.
    function filled(value: T, length: usize): Vector<T> {
        let vector = Vector<T>.new();
        vector.resize(length, value);
        return vector;
    }

    // Copy the elements of a slice. `of` moves those of an array.
    function from(items: []T): Vector<T> {
        let vector = Vector<T>.withCapacity(items.length);
        vector.append(items);
        return vector;
    }

    // Take over storage from `allocate` in which every element is initialized.
    unsafe function fromRaw(data: *mut T, length: usize): Vector<T> {
        return Vector<T> { data: data, length: length, capacity: length };
    }

    function clone(self: &Vector<T>): Vector<T> {
        return Vector<T>.from(self.asSlice());
    }

    function isEmpty(self: &Vector<T>): bool {
        return self.length == 0;
    }

    // Make room for more elements.
    function reserve(self: &mut Vector<T>, additional: usize): void {
        const needed = self.length + additional;
        if (needed <= self.capacity) { return; }
        let capacity = self.capacity * 2;
        if (capacity < needed) { capacity = needed; }
        if (capacity < 4) { capacity = 4; }
        unsafe { self.data = reallocate(self.data, self.capacity, capacity); }
        self.capacity = capacity;
    }

    // Room for more elements behind the last one. `assumeWritten` adds those
    // that were written there.
    unsafe function spare(self: &mut Vector<T>, count: usize): *mut T {
        self.reserve(count);
        return pointerAdd(self.data, self.length);
    }

    unsafe function assumeWritten(self: &mut Vector<T>, count: usize): void {
        self.length += count;
    }

    function push(self: &mut Vector<T>, value: T): void {
        if (self.length == self.capacity) { self.reserve(1); }
        unsafe { pointerWrite(pointerAdd(self.data, self.length), value); }
        self.length += 1;
    }

    function pop(self: &mut Vector<T>): T | null {
        if (self.length == 0) { return null; }
        self.length -= 1;
        return unsafe { pointerRead(pointerAdd(self.data, self.length)) };
    }

    @caller
    function at(self: &Vector<T>, index: usize): &T {
        if (index >= self.length) { panic("vector index out of bounds"); }
        return unsafe { &*pointerAdd(self.data, index) };
    }

    @caller
    function atMut(self: &mut Vector<T>, index: usize): &mut T {
        if (index >= self.length) { panic("vector index out of bounds"); }
        return unsafe { &mut *pointerAdd(self.data, index) };
    }

    function get(self: &Vector<T>, index: usize): (&T) | null {
        if (index >= self.length) { return null; }
        return unsafe { &*pointerAdd(self.data, index) };
    }

    function last(self: &Vector<T>): (&T) | null {
        if (self.length == 0) { return null; }
        return self.get(self.length - 1);
    }

    function asSlice(self: &Vector<T>): []T {
        return unsafe { sliceFrom(self.data, self.length) };
    }

    function asMutSlice(self: &mut Vector<T>): []mut T {
        return unsafe { mutSliceFrom(self.data, self.length) };
    }

    @caller
    function insert(self: &mut Vector<T>, index: usize, value: T): void {
        if (index > self.length) { panic("vector insert out of bounds"); }
        if (self.length == self.capacity) { self.reserve(1); }
        unsafe {
            const place = pointerAdd(self.data, index);
            moveElements(pointerAdd(place, 1), place, self.length - index);
            pointerWrite(place, value);
        }
        self.length += 1;
    }

    // Remove an element and close the gap.
    @caller
    function removeAt(self: &mut Vector<T>, index: usize): T {
        if (index >= self.length) { panic("vector remove out of bounds"); }
        self.length -= 1;
        unsafe {
            const place = pointerAdd(self.data, index);
            const value = pointerRead(place);
            moveElements(place, pointerAdd(place, 1), self.length - index);
            return value;
        }
    }

    // Remove the elements from `start` up to but not including `end`.
    @caller
    function removeRange(self: &mut Vector<T>, start: usize, end: usize): void {
        if (start > end || end > self.length) { panic("vector range out of bounds"); }
        unsafe {
            for (const i of start..end) { dropInPlace(pointerAdd(self.data, i)); }
            moveElements(pointerAdd(self.data, start), pointerAdd(self.data, end), self.length - end);
        }
        self.length -= end - start;
    }

    // Remove the elements for which the function returns false.
    function retain(self: &mut Vector<T>, keep: (&T) => bool): void {
        const count = self.length;
        // Elements that are not looked at yet leak when `keep` panics.
        self.length = 0;
        let kept: usize = 0;
        for (const i of 0..count) {
            unsafe {
                const place = pointerAdd(self.data, i);
                if (!keep(&*place)) {
                    dropInPlace(place);
                    continue;
                }
                if (kept != i) { moveElements(pointerAdd(self.data, kept), place, 1); }
            }
            kept += 1;
        }
        self.length = kept;
    }

    // Remove elements that are the same as the kept one before them. The
    // function gets that one first.
    function dedupBy(self: &mut Vector<T>, isSame: (&T, &T) => bool): void {
        const count = self.length;
        if (count < 2) { return; }
        // Elements that are not looked at yet leak when `isSame` panics.
        self.length = 0;
        let kept: usize = 1;
        for (const i of 1..count) {
            unsafe {
                const place = pointerAdd(self.data, i);
                if (isSame(&*pointerAdd(self.data, kept - 1), &*place)) {
                    dropInPlace(place);
                    continue;
                }
                if (kept != i) { moveElements(pointerAdd(self.data, kept), place, 1); }
            }
            kept += 1;
        }
        self.length = kept;
    }

    // Remove an element by moving the last one into its place.
    @caller
    function swapRemove(self: &mut Vector<T>, index: usize): T {
        if (index >= self.length) { panic("vector remove out of bounds"); }
        self.length -= 1;
        unsafe {
            const place = pointerAdd(self.data, index);
            const value = pointerRead(place);
            if (index != self.length) { pointerWrite(place, pointerRead(pointerAdd(self.data, self.length))); }
            return value;
        }
    }

    function truncate(self: &mut Vector<T>, length: usize): void {
        while (self.length > length) {
            self.length -= 1;
            unsafe { dropInPlace(pointerAdd(self.data, self.length)); }
        }
    }

    function clear(self: &mut Vector<T>): void {
        if (needsDrop<T>()) {
            self.truncate(0);
        } else {
            self.length = 0;
        }
    }

    // Append copies of the elements of a slice.
    function append(self: &mut Vector<T>, items: []T): void {
        self.reserve(items.length);
        if (!needsDrop<T>()) {
            if (items.length == 0) { return; }
            unsafe {
                const place = pointerAdd(self.data, self.length);
                // The compiler sees here that references in the items are kept.
                pointerWrite(place, copyOf(&items[0]));
                moveElements(place, items.pointer, items.length);
            }
            self.length += items.length;
            return;
        }
        for (const i of 0..items.length) {
            unsafe { pointerWrite(pointerAdd(self.data, self.length), copyOf(&items[i])); }
            self.length += 1;
        }
    }

    // Append the elements of another vector without copies.
    function pushAll(self: &mut Vector<T>, items: Vector<T>): void {
        let rest = items;
        if (self.isEmpty() && self.capacity < rest.length) {
            *self = rest;
            return;
        }
        self.reserve(rest.length);
        unsafe { moveElements(pointerAdd(self.data, self.length), rest.data, rest.length); }
        self.length += rest.length;
        rest.length = 0;
    }

    // Append copies of the elements that start `distance` before the end, and
    // repeat them until `count` were added.
    @caller
    function repeatEnd(self: &mut Vector<T>, distance: usize, count: usize): void {
        if (distance == 0 && count > 0 || distance > self.length) { panic("vector repeat out of bounds"); }
        self.reserve(count);
        const from = self.length - distance;
        if (!needsDrop<T>() && count <= distance) {
            unsafe { moveElements(pointerAdd(self.data, self.length), pointerAdd(self.data, from), count); }
            self.length += count;
            return;
        }
        for (const i of 0..count) {
            unsafe { pointerWrite(pointerAdd(self.data, self.length), copyOf(&*pointerAdd(self.data, from + i))); }
            self.length += 1;
        }
    }

    function resize(self: &mut Vector<T>, length: usize, value: T): void {
        if (length < self.length) { self.truncate(length); }
        self.reserve(length - self.length);
        while (self.length < length) {
            unsafe { pointerWrite(pointerAdd(self.data, self.length), copyOf(&value)); }
            self.length += 1;
        }
    }

    @caller
    function swap(self: &mut Vector<T>, left: usize, right: usize): void {
        if (left >= self.length || right >= self.length) { panic("vector swap out of bounds"); }
        unsafe {
            const first = pointerAdd(self.data, left);
            const second = pointerAdd(self.data, right);
            const value = pointerRead(first);
            pointerWrite(first, pointerRead(second));
            pointerWrite(second, value);
        }
    }

    // Consume the vector and yield its elements in order.
    function intoIterator(self: Vector<T>): VectorIterator<T> {
        return VectorIterator<T> { items: self, next: 0 };
    }

    function drop(self: &mut Vector<T>): void {
        self.clear();
        unsafe { release(self.data, self.capacity); }
        self.capacity = 0;
    }
}

export struct VectorIterator<T> implements Iterator<T> {
    private items: Vector<T>;
    private next: usize;

    function next(self: &mut VectorIterator<T>): T | null {
        if (self.next == self.items.length) { return null; }
        self.next += 1;
        return unsafe { pointerRead(pointerAdd(self.items.data, self.next - 1)) };
    }

    // Destroy the elements that were not taken.
    function drop(self: &mut VectorIterator<T>): void {
        unsafe {
            for (const i of self.next..self.items.length) { dropInPlace(pointerAdd(self.items.data, i)); }
        }
        self.items.length = 0;
    }
}

extend<T extends Display> Vector<T> implements Display {
    function format(self: &Vector<T>, out: &mut String): void {
        self.asSlice().format(out);
    }
}

extend<T extends Equal> Vector<T> {
    // Remove repeated elements that follow each other. Sort first to keep each value once.
    function dedup(self: &mut Vector<T>): void {
        self.dedupBy((left, right) => left.equals(right));
    }
}

extend<T extends Equal> Vector<T> implements Equal {
    function equals(self: &Vector<T>, other: &Vector<T>): bool {
        return self.asSlice().equals(&other.asSlice());
    }
}

extend<T extends Ordered> Vector<T> implements Ordered {
    function compare(self: &Vector<T>, other: &Vector<T>): i32 {
        return self.asSlice().compare(&other.asSlice());
    }
}

extend<T extends Hashable> Vector<T> implements Hashable {
    function hash(self: &Vector<T>, seed: u64): u64 {
        return self.asSlice().hash(seed);
    }
}

unsafe extend<T extends ThreadSafe> Vector<T> implements ThreadSafe {}
