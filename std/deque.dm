// Queues with two ends.
import { dropInPlace, panic, pointerAdd, pointerRead, pointerWrite } from "./core/intrinsics.dm";
import { allocate, moveElements, release } from "./memory.dm";

// A queue with constant-time access to both ends, stored in a ring buffer.
export struct Deque<T> implements Clone {
    private data: *mut T;
    private capacity: usize;
    private head: usize;
    readonly length: usize;

    function new(): Deque<T> {
        return Deque<T> { data: allocate<T>(0), capacity: 0, head: 0, length: 0 };
    }

    // Copy the elements of a slice.
    function from(items: []T): Deque<T> {
        let out = Deque<T>.new();
        for (const item of items) { out.pushBack(copyOf(item)); }
        return out;
    }

    function clone(self: &Deque<T>): Deque<T> {
        let out = Deque<T>.new();
        for (const i of 0..self.length) { out.pushBack(copyOf(&self[i])); }
        return out;
    }

    function isEmpty(self: &Deque<T>): bool {
        return self.length == 0;
    }

    private function slot(self: &Deque<T>, index: usize): *mut T {
        const at = self.head + index;
        return unsafe { pointerAdd(self.data, at >= self.capacity ? at - self.capacity : at) };
    }

    private function grow(self: &mut Deque<T>): void {
        const capacity = (self.capacity * 2).max(4);
        const data = allocate<T>(capacity);
        const first = (self.capacity - self.head).min(self.length);
        unsafe {
            moveElements(data, pointerAdd(self.data, self.head), first);
            moveElements(pointerAdd(data, first), self.data, self.length - first);
            release(self.data, self.capacity);
        }
        self.data = data;
        self.capacity = capacity;
        self.head = 0;
    }

    function pushBack(self: &mut Deque<T>, value: T): void {
        if (self.length == self.capacity) { self.grow(); }
        unsafe { pointerWrite(self.slot(self.length), value); }
        self.length += 1;
    }

    function pushFront(self: &mut Deque<T>, value: T): void {
        if (self.length == self.capacity) { self.grow(); }
        self.head = self.head == 0 ? self.capacity - 1 : self.head - 1;
        unsafe { pointerWrite(self.slot(0), value); }
        self.length += 1;
    }

    function popFront(self: &mut Deque<T>): T | null {
        if (self.length == 0) { return null; }
        const value = unsafe { pointerRead(self.slot(0)) };
        self.head = self.head + 1 == self.capacity ? 0 : self.head + 1;
        self.length -= 1;
        return value;
    }

    function popBack(self: &mut Deque<T>): T | null {
        if (self.length == 0) { return null; }
        self.length -= 1;
        return unsafe { pointerRead(self.slot(self.length)) };
    }

    // Count from the front.
    @caller
    function at(self: &Deque<T>, index: usize): &T {
        if (index >= self.length) { panic("deque index out of bounds"); }
        return unsafe { &*self.slot(index) };
    }

    @caller
    function atMut(self: &mut Deque<T>, index: usize): &mut T {
        if (index >= self.length) { panic("deque index out of bounds"); }
        return unsafe { &mut *self.slot(index) };
    }

    function front(self: &Deque<T>): (&T) | null {
        return self.length == 0 ? null : Some(self.at(0));
    }

    function back(self: &Deque<T>): (&T) | null {
        return self.length == 0 ? null : Some(self.at(self.length - 1));
    }

    // The elements from the front to the back.
    function iterate(self: &Deque<T>): DequeIterator<T> {
        return DequeIterator<T> { items: self, at: 0 };
    }

    // Consume the queue and yield its elements from the front to the back.
    function intoIterator(self: Deque<T>): DequeElements<T> {
        return DequeElements<T> { items: self };
    }

    function clear(self: &mut Deque<T>): void {
        while (self.length > 0) {
            self.length -= 1;
            unsafe { dropInPlace(self.slot(self.length)); }
        }
        self.head = 0;
    }

    function drop(self: &mut Deque<T>): void {
        self.clear();
        unsafe { release(self.data, self.capacity); }
        self.capacity = 0;
    }
}

unsafe extend<T extends ThreadSafe> Deque<T> implements ThreadSafe {}

export struct DequeIterator<T> implements Iterator<&T> {
    private items: &Deque<T>;
    private at: usize;

    function next(self: &mut DequeIterator<T>): (&T) | null {
        if (self.at >= self.items.length) { return null; }
        self.at += 1;
        return Some(self.items.at(self.at - 1));
    }
}

export struct DequeElements<T> implements Iterator<T> {
    private items: Deque<T>;

    function next(self: &mut DequeElements<T>): T | null {
        return self.items.popFront();
    }
}

extend<T extends Display> Deque<T> implements Display {
    function format(self: &Deque<T>, out: &mut String): void {
        out.push("[");
        for (const i of 0..self.length) {
            if (i > 0) { out.push(", "); }
            out.push(`${self.at(i)}`);
        }
        out.push("]");
    }
}
