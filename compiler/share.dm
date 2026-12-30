// Helpers for phases that use several threads.
import { processorCount } from "std/thread";

// A value that threads read while its owner waits for them. Nothing may
// change the value in the meantime, except places that only one thread uses.
export struct Lent<T> {
    private address: usize;

    function new(value: &T): Lent<T> {
        return Lent<T> { address: value as *const T as usize };
    }

    function get(self: &Lent<T>): &T {
        return unsafe { &*(self.address as *const T) };
    }
}

// How many threads are worth their start for an amount of work.
export function threadsFor(work: usize, share: usize): usize {
    return processorCount().min(work / share + 1);
}
