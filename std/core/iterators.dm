// Iterators that change the items of other iterators.
import { Iterator } from "./interfaces.dm";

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
}
