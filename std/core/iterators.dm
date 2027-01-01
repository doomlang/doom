// Iterators that change the items of other iterators, and ranges.
import { String } from "../string.dm";
import { copyOf, mutSliceFrom, pointerAdd } from "./intrinsics.dm";
import { Clone, Display, Equal, Float, Hashable, Integer, Iterator } from "./interfaces.dm";

// The integers of `start..end`, or of `start..=end` with the end.
export struct Range<T> implements Clone, Equal {
    start: T;
    end: T;
    inclusive: bool;
}

extend<T extends Integer> Range<T> implements Iterator<T> {
    function next(self: &mut Range<T>): T | null {
        if (self.isEmpty()) { return null; }
        const value = self.start;
        // The end may be the largest value of its type.
        if (value == self.end) { self.inclusive = false; } else { self.start += 1; }
        return value;
    }

    function isEmpty(self: &Range<T>): bool {
        return self.inclusive ? self.start > self.end : self.start >= self.end;
    }

    function has(self: &Range<T>, value: T): bool {
        return value >= self.start && (self.inclusive ? value <= self.end : value < self.end);
    }

    // The same integers from the last to the first.
    function reverse(self: Range<T>): Reversed<T> {
        return Reversed<T> { range: self };
    }
}

extend<T extends Display> Range<T> implements Display {
    function format(self: &Range<T>, out: &mut String): void {
        self.start.format(out);
        out.push(self.inclusive ? "..=" : "..");
        self.end.format(out);
    }
}

export struct Reversed<T> {
    range: Range<T>;
}

extend<T extends Integer> Reversed<T> implements Iterator<T> {
    function next(self: &mut Reversed<T>): T | null {
        const range = &mut self.range;
        if (range.isEmpty()) { return null; }
        if (range.inclusive) {
            const value = range.end;
            // The start may be the smallest value of its type.
            if (value == range.start) { range.inclusive = false; } else { range.end -= 1; }
            return value;
        }
        range.end -= 1;
        return range.end;
    }
}

export struct Mapped<I, T, U> {
    source: I;
    change: (T) => U;
}

extend<I extends Iterator<T>, T, U> Mapped<I, T, U> implements Iterator<U> {
    function next(self: &mut Mapped<I, T, U>): U | null {
        const item = self.source.next();
        if (item.isNone()) { return null; }
        return Some((self.change)(item!));
    }
}

export struct Filtered<I, T> {
    source: I;
    keep: (&T) => bool;
}

extend<I extends Iterator<T>, T> Filtered<I, T> implements Iterator<T> {
    function next(self: &mut Filtered<I, T>): T | null {
        return self.source.find(self.keep);
    }
}

export struct Taken<I> {
    source: I;
    left: usize;
}

extend<I extends Iterator<T>, T> Taken<I> implements Iterator<T> {
    function next(self: &mut Taken<I>): T | null {
        if (self.left == 0) { return null; }
        self.left -= 1;
        return self.source.next();
    }
}

export struct Skipped<I> {
    source: I;
    left: usize;
}

extend<I extends Iterator<T>, T> Skipped<I> implements Iterator<T> {
    function next(self: &mut Skipped<I>): T | null {
        while (self.left > 0) {
            self.left -= 1;
            if (self.source.next().isNone()) { self.left = 0; }
        }
        return self.source.next();
    }
}

export struct TakenWhile<I, T> {
    source: I;
    test: (&T) => bool;
    done: bool;
}

extend<I extends Iterator<T>, T> TakenWhile<I, T> implements Iterator<T> {
    function next(self: &mut TakenWhile<I, T>): T | null {
        if (self.done) { return null; }
        const item = self.source.next();
        const matches = match (&item) {
            Some(value) => (self.test)(value),
            None => false,
        };
        if (matches) { return item; }
        self.done = true;
        return null;
    }
}

export struct Stepped<I> {
    source: I;
    step: usize;
    first: bool;
}

extend<I extends Iterator<T>, T> Stepped<I> implements Iterator<T> {
    function next(self: &mut Stepped<I>): T | null {
        const skipped = self.first ? 0 : self.step - 1;
        self.first = false;
        for (const _ of 0..skipped) {
            if (self.source.next().isNone()) { return null; }
        }
        return self.source.next();
    }
}

export struct Counted<I> {
    source: I;
    index: usize;
}

extend<I extends Iterator<T>, T> Counted<I> implements Iterator<(usize, T)> {
    function next(self: &mut Counted<I>): (usize, T) | null {
        const item = self.source.next();
        if (item.isNone()) { return null; }
        self.index += 1;
        return Some((self.index - 1, item!));
    }
}

export struct Zipped<I, J> {
    left: I;
    right: J;
}

extend<I extends Iterator<A>, J extends Iterator<B>, A, B> Zipped<I, J> implements Iterator<(A, B)> {
    function next(self: &mut Zipped<I, J>): (A, B) | null {
        const left = self.left.next();
        if (left.isNone()) { return null; }
        const right = self.right.next();
        if (right.isNone()) { return null; }
        return Some((left!, right!));
    }
}

export struct Chained<I, J> {
    first: I;
    second: J;
    inSecond: bool;
}

extend<I extends Iterator<T>, J extends Iterator<T>, T> Chained<I, J> implements Iterator<T> {
    function next(self: &mut Chained<I, J>): T | null {
        if (!self.inSecond) {
            const item = self.first.next();
            if (item.isSome()) { return item; }
            self.inSecond = true;
        }
        return self.second.next();
    }
}

// References to the items of a slice.
export struct SliceIterator<T> implements Iterator<&T> {
    items: []T;

    function next(self: &mut SliceIterator<T>): (&T) | null {
        const items = self.items;
        if (items.length == 0) { return null; }
        self.items = items[1..];
        return &items[0];
    }

    // The same items from the last to the first.
    function reverse(self: SliceIterator<T>): BackwardIterator<T> {
        return BackwardIterator<T> { items: self.items };
    }
}

// References to the items of a slice that can change them.
export struct MutableIterator<T> implements Iterator<&mut T> {
    items: []mut T;

    function next(self: &mut MutableIterator<T>): (&mut T) | null {
        const length = self.items.length;
        if (length == 0) { return null; }
        const first = self.items.pointer;
        // Nobody gets the same item twice, so the references stay apart.
        unsafe {
            self.items = mutSliceFrom(pointerAdd(first, 1), length - 1);
            return &mut *first;
        }
    }
}

export struct BackwardIterator<T> implements Iterator<&T> {
    items: []T;

    function next(self: &mut BackwardIterator<T>): (&T) | null {
        const items = self.items;
        if (items.length == 0) { return null; }
        self.items = items[..items.length - 1];
        return &items[items.length - 1];
    }
}

export struct Chunks<T> implements Iterator<[]T> {
    items: []T;
    size: usize;

    function next(self: &mut Chunks<T>): []T | null {
        const items = self.items;
        if (items.length == 0) { return null; }
        const count = self.size.min(items.length);
        self.items = items[count..];
        return items[..count];
    }
}

export struct Windows<T> implements Iterator<[]T> {
    items: []T;
    size: usize;

    function next(self: &mut Windows<T>): []T | null {
        const items = self.items;
        if (items.length < self.size) { return null; }
        self.items = items[1..];
        return items[..self.size];
    }
}

// The items of the iterators that a function returns, one after the other.
export struct Flattened<I, T, J> {
    source: I;
    change: (T) => J;
    current: J | null;
}

extend<I extends Iterator<T>, T, J extends Iterator<U>, U> Flattened<I, T, J> implements Iterator<U> {
    function next(self: &mut Flattened<I, T, J>): U | null {
        while (true) {
            if (self.current != null) {
                const item = self.current!.next();
                if (item.isSome()) { return item; }
            }
            const outer = self.source.next();
            if (outer.isNone()) { return null; }
            self.current = (self.change)(outer!);
        }
    }
}

export struct Selected<I, T, U> {
    source: I;
    change: (T) => U | null;
}

extend<I extends Iterator<T>, T, U> Selected<I, T, U> implements Iterator<U> {
    function next(self: &mut Selected<I, T, U>): U | null {
        while (true) {
            const item = self.source.next();
            if (item.isNone()) { return null; }
            const changed = (self.change)(item!);
            if (changed.isSome()) { return changed; }
        }
    }
}

export struct SkippedWhile<I, T> {
    source: I;
    test: (&T) => bool;
    started: bool;
}

extend<I extends Iterator<T>, T> SkippedWhile<I, T> implements Iterator<T> {
    function next(self: &mut SkippedWhile<I, T>): T | null {
        while (true) {
            const item = self.source.next();
            if (self.started) { return item; }
            const isSkipped = match (&item) {
                Some(value) => (self.test)(value),
                None => false,
            };
            if (isSkipped) { continue; }
            self.started = true;
            return item;
        }
    }
}

export struct Peekable<I, T> {
    source: I;
    // The next item, once `peek` has loaded it.
    ahead: T | null;
    isLoaded: bool;
}

extend<I extends Iterator<T>, T> Peekable<I, T> implements Iterator<T> {
    function next(self: &mut Peekable<I, T>): T | null {
        if (!self.isLoaded) { return self.source.next(); }
        self.isLoaded = false;
        return self.ahead.take();
    }

    // The next item, which stays in the iterator.
    function peek(self: &mut Peekable<I, T>): (&T) | null {
        if (!self.isLoaded) {
            self.ahead = self.source.next();
            self.isLoaded = true;
        }
        return match (&self.ahead) {
            Some(value) => Some(value),
            None => null,
        };
    }

    // The next item if it passes a test. Another item stays in the iterator.
    function nextIf(self: &mut Peekable<I, T>, test: (&T) => bool): T | null {
        const item = self.peek();
        if (item == null || !test(item!)) { return null; }
        return self.next();
    }
}

extend<I extends Iterator<T>, T extends Ordered> I {
    // All items from the smallest to the largest.
    function sorted(self: I): Vector<T> {
        let items = self.collect();
        items.sort();
        return items;
    }
}

extend<I extends Iterator<&T>, T extends Clone> I {
    // Copies of the items that references point to.
    function cloned(self: I): Mapped<I, &T, T> {
        return self.map((item) => copyOf(item));
    }
}

extend<I extends Iterator<Result<T, E>>, T, E> I {
    // The values of all results, or the first error, after which nothing more
    // is taken from the iterator.
    function collectResults(self: I): Result<Vector<T>, E> {
        let source = self;
        let out = Vector<T>.new();
        while (source.next() is Some(item)) { out.push(item?); }
        return Ok(out);
    }
}

extend<I extends Iterator<(K, V)>, K extends Hashable, V> I {
    // A map of keys and values, of which the last one counts for each key.
    function collectMap(self: I): Map<K, V> {
        let source = self;
        let out = Map<K, V>.new();
        while (source.next() is Some((key, value))) { const _ = out.set(key, value); }
        return out;
    }
}

extend<I extends Iterator<T>, T> I {
    // The items by the key that a function returns, each group in order.
    function groupBy<K extends Hashable>(self: I, key: (&T) => K): Map<K, Vector<T>> {
        let source = self;
        let out = Map<K, Vector<T>>.new();
        while (source.next() is Some(item)) { out.getOrSet(key(&item), Vector.new()).push(item); }
        return out;
    }

    // All items in the order of a function that returns a negative number if the
    // first of two items comes before the second.
    function sortedBy(self: I, compare: (&T, &T) => i32): Vector<T> {
        let items = self.collect();
        items.sortBy(compare);
        return items;
    }

    // All items in the order of a part of them, such as their name.
    function sortedByKey<K extends Ordered>(self: I, key: (&T) => K): Vector<T> {
        let items = self.collect();
        items.sortByKey(key);
        return items;
    }
}

extend<I extends Iterator<T>, T extends Display> I {
    // The text of all items with a separator between them.
    function join(self: I, separator: str): String {
        let source = self;
        let out = String.new();
        let isFirst = true;
        while (source.next() is Some(item)) {
            if (!isFirst) { out.push(separator); }
            isFirst = false;
            item.format(&mut out);
        }
        return out;
    }
}

extend<I extends Iterator<T>, T extends Integer> I {
    // Add numbers. The sum of nothing is zero.
    function sum(self: I): T {
        return self.reduce(0 as T, (total, item) => total + item);
    }

    // Multiply numbers. The product of nothing is one.
    function product(self: I): T {
        return self.reduce(1 as T, (total, item) => total * item);
    }
}

extend<I extends Iterator<&T>, T extends Integer> I {
    // Add numbers. The sum of nothing is zero.
    function sum(self: I): T {
        return self.reduce(0 as T, (total, item) => total + *item);
    }

    // Multiply numbers. The product of nothing is one.
    function product(self: I): T {
        return self.reduce(1 as T, (total, item) => total * *item);
    }
}

extend<I extends Iterator<T>, T extends Float> I {
    // Add numbers. The sum of nothing is zero.
    function sum(self: I): T {
        return self.reduce(0 as T, (total, item) => total + item);
    }

    // Multiply numbers. The product of nothing is one.
    function product(self: I): T {
        return self.reduce(1 as T, (total, item) => total * item);
    }
}

extend<I extends Iterator<&T>, T extends Float> I {
    // Add numbers. The sum of nothing is zero.
    function sum(self: I): T {
        return self.reduce(0 as T, (total, item) => total + *item);
    }

    // Multiply numbers. The product of nothing is one.
    function product(self: I): T {
        return self.reduce(1 as T, (total, item) => total * *item);
    }
}

// A reference to an iterator takes items out of it, and the others stay there:
// `(&mut lines).take(3)`.
extend<I extends Iterator<T>, T> &mut I implements Iterator<T> {
    function next(self: &mut &mut I): T | null { return (**self).next(); }
}
