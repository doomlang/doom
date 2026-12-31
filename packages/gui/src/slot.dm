// A value that changes behind a shared reference. In contrast to `Cell`, it needs
// no closure for that, which suits values that hold functions.
import { allocate, dropInPlace, pointerWrite, release, replace } from "std/memory";

// The state of the program lives in slots on the main thread. Every reference that
// `get` returns must end before a function of the program runs, because that
// function can change the same slot.
export struct Slot<T> {
    private place: *mut T;

    function new(value: T): Slot<T> {
        const place = allocate<T>(1);
        unsafe { pointerWrite(place, value); }
        return Slot<T> { place: place };
    }

    function get(self: &Slot<T>): &mut T { return unsafe { &mut *self.place }; }

    function set(self: &Slot<T>, value: T): void { const _ = self.swap(value); }

    // Returns the old value.
    function swap(self: &Slot<T>, value: T): T { return replace(self.get(), value); }

    function drop(self: &mut Slot<T>): void {
        unsafe {
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}
