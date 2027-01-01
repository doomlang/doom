import { String } from "../string.dm";
import { Vector } from "../vector.dm";
import {
    Chained, Counted, Filtered, Flattened, Mapped, Peekable, Selected, Skipped, SkippedWhile, Stepped, Taken, TakenWhile, Zipped,
} from "./iterators.dm";

// Append readable text. Template literals and `println` use this.
export interface Display {
    function format(self: &Self, out: &mut String): void;

    function toString(self: &Self): String {
        let out = String.new();
        self.format(&mut out);
        return out;
    }
}

// Creates an independent copy. The compiler writes the methods of Clone,
// Display, Equal, Ordered, and Hashable for types that declare them without
// a body, by combining the fields.
export interface Clone {
    function clone(self: &Self): Self;
}

// Enables `==` and `!=` on structs and enums with payloads.
export interface Equal {
    function equals(self: &Self, other: &Self): bool;
}

// A negative result orders `self` first. Enables `<`, `<=`, `>`, and `>=`.
export interface Ordered {
    function compare(self: &Self, other: &Self): i32;
}

// The operators of a type: `+`, `-`, `*`, `/`, `%`, and `-` before a value.
// They also enable `+=` and the others that change a variable. All numbers
// have them, so generic functions can ask for `T extends Add & Multiply`.
export interface Add {
    function add(self: &Self, other: &Self): Self;
}

export interface Subtract {
    function subtract(self: &Self, other: &Self): Self;
}

export interface Multiply {
    function multiply(self: &Self, other: &Self): Self;
}

export interface Divide {
    function divide(self: &Self, other: &Self): Self;
}

export interface Remainder {
    function remainder(self: &Self, other: &Self): Self;
}

export interface Negate {
    function negate(self: &Self): Self;
}

// Enables `value * factor` and `factor * value` with another type, such as a
// vector and a number.
export interface Scale<N> {
    function scale(self: &Self, factor: N): Self;
}

// Equal values must return equal hashes for the same seed. Every run of a
// program uses another one, so nobody can choose keys that collide in a map.
// For several parts, the hash of one is the seed of the next:
//
//     return self.last.hash(self.first.hash(seed));
export interface Hashable {
    function hash(self: &Self, seed: u64): u64;
}

// Lends a value that it keeps somewhere else, such as on the heap. The methods
// and fields of that value work on the holder as well, and `&holder` can be
// passed where a `&T` is expected. A method `getMut(self: &mut Self): &mut T`
// allows the same for changes.
export interface Holder<T> {
    function get(self: &Self): &T;
}

// Runs before the fields of a value are destroyed.
export interface Drop {
    function drop(self: &mut Self): void;
}

// `for (const item of iterator)` calls `next` until it returns null. The
// methods that return iterators do nothing until those are used.
export interface Iterator<T> {
    function next(self: &mut Self): T | null;

    function map<U>(self: Self, change: (T) => U): Mapped<Self, T, U> {
        return Mapped<Self, T, U> { source: self, change: change };
    }

    function filter(self: Self, keep: (&T) => bool): Filtered<Self, T> {
        return Filtered<Self, T> { source: self, keep: keep };
    }

    // The first items.
    function take(self: Self, count: usize): Taken<Self> {
        return Taken<Self> { source: self, left: count };
    }

    // Everything but the first items.
    function skip(self: Self, count: usize): Skipped<Self> {
        return Skipped<Self> { source: self, left: count };
    }

    // Items up to the first one that fails a test.
    function takeWhile(self: Self, test: (&T) => bool): TakenWhile<Self, T> {
        return TakenWhile<Self, T> { source: self, test: test, done: false };
    }

    // The first item and every item `step` places after another.
    @caller
    function stepBy(self: Self, step: usize): Stepped<Self> {
        assert(step > 0, "the step must be positive");
        return Stepped<Self> { source: self, step: step, first: true };
    }

    // Pairs of an index and an item.
    function enumerate(self: Self): Counted<Self> {
        return Counted<Self> { source: self, index: 0 };
    }

    // Pairs with the items of another iterator, up to the shorter end.
    function zip<J>(self: Self, other: J): Zipped<Self, J> {
        return Zipped<Self, J> { left: self, right: other };
    }

    // Continue with another iterator after this one.
    function chain<J>(self: Self, other: J): Chained<Self, J> {
        return Chained<Self, J> { first: self, second: other, inSecond: false };
    }

    // The items of the iterators that a function returns for each item.
    function flatMap<J>(self: Self, change: (T) => J): Flattened<Self, T, J> {
        return Flattened<Self, T, J> { source: self, change: change, current: null };
    }

    function collect(self: Self): Vector<T> {
        let source = self;
        let out = Vector<T>.new();
        while (true) {
            const item = source.next();
            if (item.isNone()) { return out; }
            out.push(item!);
        }
    }

    function count(self: Self): usize {
        let source = self;
        let count: usize = 0;
        while (source.next().isSome()) { count += 1; }
        return count;
    }

    function forEach(self: Self, visit: (T) => void): void {
        let source = self;
        while (true) {
            const item = source.next();
            if (item.isNone()) { return; }
            visit(item!);
        }
    }

    // Combine all items into one value.
    function reduce<U>(self: Self, start: U, combine: (U, T) => U): U {
        let source = self;
        let value = start;
        while (true) {
            const item = source.next();
            if (item.isNone()) { return value; }
            value = combine(value, item!);
        }
    }

    // The first item that passes a test.
    function find(self: &mut Self, test: (&T) => bool): T | null {
        while (true) {
            const item = self.next();
            const matches = match (&item) {
                Some(value) => test(value),
                None => true,
            };
            if (matches) { return item; }
        }
    }

    // Position of the first item that passes a test.
    function findIndex(self: Self, test: (T) => bool): usize | null {
        let source = self;
        let index: usize = 0;
        while (true) {
            const item = source.next();
            if (item.isNone()) { return null; }
            if (test(item!)) { return index; }
            index += 1;
        }
    }

    // The items that a function returns, without the missing ones.
    function filterMap<U>(self: Self, change: (T) => U | null): Selected<Self, T, U> {
        return Selected<Self, T, U> { source: self, change: change };
    }

    // The items from the first one on that fails a test.
    function skipWhile(self: Self, test: (&T) => bool): SkippedWhile<Self, T> {
        return SkippedWhile<Self, T> { source: self, test: test, started: false };
    }

    // An iterator that can show its next item before taking it.
    function peekable(self: Self): Peekable<Self, T> {
        return Peekable<Self, T> { source: self, ahead: null, isLoaded: false };
    }

    // The items that pass a test, and all others.
    function partition(self: Self, test: (&T) => bool): (Vector<T>, Vector<T>) {
        let source = self;
        let (passed, others) = (Vector<T>.new(), Vector<T>.new());
        while (true) {
            const item = source.next();
            if (item.isNone()) { return (passed, others); }
            const value = item!;
            if (test(&value)) { passed.push(value); } else { others.push(value); }
        }
    }

    // The item that comes first in the order of a comparison.
    function minBy(self: Self, compare: (&T, &T) => i32): T | null {
        let source = self;
        let best = source.next();
        while (best.isSome()) {
            const item = source.next();
            if (item.isNone()) { break; }
            const value = item!;
            if (compare(&value, &best!) < 0) { best = Some(value); }
        }
        return best;
    }

    // The item that comes last in the order of a comparison.
    function maxBy(self: Self, compare: (&T, &T) => i32): T | null {
        return self.minBy((left, right) => compare(right, left));
    }

    // The item for which a function returns the smallest or largest value, as
    // in `people.minByKey((person) => person.age)`. The first one wins a tie.
    function minByKey<K>(self: Self, key: (&T) => K): T | null {
        return self.minBy((left, right) => key(left).compare(&key(right)));
    }

    function maxByKey<K>(self: Self, key: (&T) => K): T | null {
        return self.minBy((left, right) => key(right).compare(&key(left)));
    }

    // The smallest and largest item. The first one wins a tie.
    function min(self: Self): T | null {
        let source = self;
        let best = source.next();
        while (best != null) {
            const item = source.next();
            if (item.isNone()) { break; }
            if (item!.compare(&best!) < 0) { best = item; }
        }
        return best;
    }

    function max(self: Self): T | null {
        let source = self;
        let best = source.next();
        while (best != null) {
            const item = source.next();
            if (item.isNone()) { break; }
            if (item!.compare(&best!) > 0) { best = item; }
        }
        return best;
    }

    // The last item.
    function last(self: Self): T | null {
        let source = self;
        let last: T | null = null;
        while (true) {
            const item = source.next();
            if (item.isNone()) { return last; }
            last = item;
        }
    }

    function some(self: Self, test: (T) => bool): bool {
        let source = self;
        while (true) {
            const item = source.next();
            if (item.isNone()) { return false; }
            if (test(item!)) { return true; }
        }
    }

    function every(self: Self, test: (T) => bool): bool {
        let source = self;
        while (true) {
            const item = source.next();
            if (item.isNone()) { return true; }
            if (!test(item!)) { return false; }
        }
    }
}

// Other threads can use the value. The compiler derives this from the parts
// of a type. Types with raw pointers assert it with `unsafe extend`.
export interface ThreadSafe {}

// Satisfied by built-in types only.
export interface Integer {}
export interface Float {}
// Vectors with lanes of a type.
export interface Simd<T> {}
export interface Copy {}
