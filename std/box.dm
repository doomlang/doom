// Heap storage with single and shared ownership.
import { dropInPlace, forget, panic, pointerRead, pointerWrite, requireApart } from "./core/intrinsics.dm";
import { allocate, release } from "./memory.dm";

// Owns one value on the heap. Useful for recursive types.
export struct Box<T> implements Clone, Holder<T> {
    private place: *mut T;

    function new(value: T): Box<T> {
        const place = allocate<T>(1);
        unsafe { pointerWrite(place, value); }
        return Box<T> { place: place };
    }

    function clone(self: &Box<T>): Box<T> {
        return Box.new(copyOf(self.get()));
    }

    function get(self: &Box<T>): &T {
        return unsafe { &*self.place };
    }

    function getMut(self: &mut Box<T>): &mut T {
        return unsafe { &mut *self.place };
    }

    // Move the value back out.
    function unwrap(self: Box<T>): T {
        const place = self.place;
        forget(self);
        unsafe {
            const value = pointerRead(place);
            release(place, 1);
            return value;
        }
    }

    function drop(self: &mut Box<T>): void {
        unsafe {
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}

extend<T extends Display> Box<T> implements Display {
    function format(self: &Box<T>, out: &mut String): void {
        self.get().format(out);
    }
}

extend<T extends Equal> Box<T> implements Equal {
    function equals(self: &Box<T>, other: &Box<T>): bool {
        return self.get().equals(other.get());
    }
}

extend<T extends Ordered> Box<T> implements Ordered {
    function compare(self: &Box<T>, other: &Box<T>): i32 {
        return self.get().compare(other.get());
    }
}

extend<T extends Hashable> Box<T> implements Hashable {
    function hash(self: &Box<T>, seed: u64): u64 {
        return self.get().hash(seed);
    }
}

struct Shared<T> {
    owners: usize;
    // Weak references, plus one while any owner exists.
    observers: usize;
    value: T;
}

// Shares a value between several owners on one thread. The last owner
// destroys it. Cycles of owners are never destroyed, so break them with Weak.
export struct Rc<T> implements Holder<T> {
    private place: *mut Shared<T>;

    function new(value: T): Rc<T> {
        const place = allocate<Shared<T>>(1);
        unsafe { pointerWrite(place, Shared<T> { owners: 1, observers: 1, value: value }); }
        return Rc<T> { place: place };
    }

    // Create another owner of the same value.
    function share(self: &Rc<T>): Rc<T> {
        unsafe { (*self.place).owners += 1; }
        return Rc<T> { place: self.place };
    }

    function get(self: &Rc<T>): &T {
        return unsafe { &(*self.place).value };
    }

    // Exclusive access, or null while other owners or observers exist.
    function getMut(self: &mut Rc<T>): (&mut T) | null {
        unsafe {
            if ((*self.place).owners != 1 || (*self.place).observers != 1) { return null; }
            return &mut (*self.place).value;
        }
    }

    function owners(self: &Rc<T>): usize {
        return unsafe { (*self.place).owners };
    }

    function isSame(self: &Rc<T>, other: &Rc<T>): bool {
        return self.place == other.place;
    }

    function weak(self: &Rc<T>): Weak<T> {
        unsafe { (*self.place).observers += 1; }
        return Weak<T> { place: self.place };
    }

    function drop(self: &mut Rc<T>): void {
        unsafe {
            (*self.place).owners -= 1;
            if ((*self.place).owners != 0) { return; }
            dropInPlace(&mut (*self.place).value);
            releaseObserver(self.place);
        }
    }
}

extend<T extends Display> Rc<T> implements Display {
    function format(self: &Rc<T>, out: &mut String): void {
        self.get().format(out);
    }
}

extend<T extends Equal> Rc<T> implements Equal {
    function equals(self: &Rc<T>, other: &Rc<T>): bool {
        return self.get().equals(other.get());
    }
}

extend<T extends Ordered> Rc<T> implements Ordered {
    function compare(self: &Rc<T>, other: &Rc<T>): i32 {
        return self.get().compare(other.get());
    }
}

extend<T extends Hashable> Rc<T> implements Hashable {
    function hash(self: &Rc<T>, seed: u64): u64 {
        return self.get().hash(seed);
    }
}

// Refers to a shared value without keeping it alive.
export struct Weak<T> {
    private place: *mut Shared<T>;

    // Get an owner, or null when the value was destroyed.
    function upgrade(self: &Weak<T>): Rc<T> | null {
        unsafe {
            if ((*self.place).owners == 0) { return null; }
            (*self.place).owners += 1;
        }
        return Rc<T> { place: self.place };
    }

    function drop(self: &mut Weak<T>): void {
        unsafe { releaseObserver(self.place); }
    }
}

unsafe function releaseObserver<T>(place: *mut Shared<T>): void {
    (*place).observers -= 1;
    if ((*place).observers == 0) { release(place, 1); }
}

// Allows changes through a shared reference on one thread. Conflicting
// access stops the program.
export struct Cell<T> {
    private state: *mut CellState<T>;

    function new(value: T): Cell<T> {
        const state = allocate<CellState<T>>(1);
        unsafe { pointerWrite(state, CellState<T> { busy: false, value: value }); }
        return Cell<T> { state: state };
    }

    // Store a value and return the old one.
    @caller
    function replace(self: &Cell<T>, value: T): T {
        unsafe {
            if ((*self.state).busy) { panic("the cell is in use"); }
            const old = pointerRead(&(*self.state).value);
            pointerWrite(&mut (*self.state).value, value);
            return old;
        }
    }

    // Store a value and destroy the old one.
    @caller
    function set(self: &Cell<T>, value: T): void { const _ = self.replace(value); }

    // Visit the value with exclusive access.
    @caller
    function update<R>(self: &Cell<T>, change: once (&mut T) => R): R {
        requireApart(change);
        unsafe {
            if ((*self.state).busy) { panic("the cell is in use"); }
            (*self.state).busy = true;
            const result = change(&mut (*self.state).value);
            (*self.state).busy = false;
            return result;
        }
    }

    function drop(self: &mut Cell<T>): void {
        unsafe {
            dropInPlace(self.state);
            release(self.state, 1);
        }
    }
}

struct CellState<T> {
    busy: bool;
    value: T;
}

extend<T extends Copy> Cell<T> {
    function get(self: &Cell<T>): T {
        return self.update((value) => *value);
    }
}

unsafe extend<T extends ThreadSafe> Box<T> implements ThreadSafe {}

// Owns a value of any type that implements an interface, such as
// `Owned<dyn Shape>`. Collections can hold different types this way.
export struct Owned<D> implements Holder<D> {
    private value: &mut D;
    private place: *mut void;
    private destroy: (*mut void) => void;

    // Move a value to the heap.
    function from<T>(value: T): Owned<D> {
        const place = allocate<T>(1);
        unsafe { pointerWrite(place, value); }
        const destroy = (place: *mut void) => {
            unsafe {
                dropInPlace(place as *mut T);
                release(place as *mut T, 1);
            }
        };
        return Owned<D> { value: unsafe { &mut *place }, place: place, destroy: destroy };
    }

    // The same as `from`.
    function new<T>(value: T): Owned<D> { return Owned.from(value); }

    function get(self: &Owned<D>): &D {
        return self.value;
    }

    function getMut(self: &mut Owned<D>): &mut D {
        return self.value;
    }

    function drop(self: &mut Owned<D>): void {
        (self.destroy)(self.place);
    }
}
