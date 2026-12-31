// A priority queue that returns its largest element first.
export struct Heap<T> {
    private items: Vector<T>;
    readonly length: usize;

    function new(): Heap<T> {
        return Heap<T> { items: Vector.new(), length: 0 };
    }

    // Copy the elements of a slice.
    function from(items: []T): Heap<T> {
        let heap = Heap<T>.new();
        for (const item of items) { heap.push(copyOf(item)); }
        return heap;
    }

    function isEmpty(self: &Heap<T>): bool {
        return self.length == 0;
    }

    function peek(self: &Heap<T>): (&T) | null {
        return self.items.get(0);
    }

    function push(self: &mut Heap<T>, value: T): void {
        self.items.push(value);
        self.length += 1;
        let at = self.items.length - 1;
        while (at > 0) {
            const parent = (at - 1) / 2;
            if (self.items[at].compare(&self.items[parent]) <= 0) { return; }
            self.items.swap(at, parent);
            at = parent;
        }
    }

    function pop(self: &mut Heap<T>): T | null {
        if (self.length == 0) { return null; }
        self.length -= 1;
        const top = self.items.swapRemove(0);
        const count = self.length;
        let at: usize = 0;
        while (true) {
            let child = at * 2 + 1;
            if (child >= count) { break; }
            if (child + 1 < count && self.items[child + 1].compare(&self.items[child]) > 0) { child += 1; }
            if (self.items[child].compare(&self.items[at]) <= 0) { break; }
            self.items.swap(at, child);
            at = child;
        }
        return top;
    }
}

// Reverses the order of a value, which turns a Heap into a smallest-first
// queue.
export struct Reverse<T> implements Ordered {
    value: T;

    function compare(self: &Reverse<T>, other: &Reverse<T>): i32 {
        return other.value.compare(&self.value);
    }
}
