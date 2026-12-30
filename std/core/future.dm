// The contract between async functions and the code that runs them.
import { dropInPlace, forget, maxValue, panic, pointerRead, pointerWrite, requireStatic } from "./intrinsics.dm";
import { allocate, release } from "../memory.dm";
import { Vector } from "../vector.dm";

// A socket that a future waits for.
export struct Wait {
    handle: i64;
    read: bool;
    write: bool;
}

// Work that runs next to the future that started it.
export struct Task {
    private place: *mut Future<void>;

    // Tasks can outlive their creator, so they cannot borrow from it.
    function new(future: Future<void>): Task {
        requireStatic(&future);
        const place = allocate<Future<void>>(1);
        unsafe { pointerWrite(place, future); }
        return Task { place: place };
    }

    // Continue the work and return whether it is finished.
    function poll(self: &mut Task, context: &mut FutureContext): bool {
        const future = unsafe { &mut *self.place };
        future.poll(context);
        return future.isFinished();
    }

    function drop(self: &mut Task): void {
        unsafe {
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}

// Collects what the polled futures wait for.
export struct FutureContext {
    waits: Vector<Wait>;
    // Earliest wake-up on the monotonic clock in nanoseconds, or the largest value.
    deadline: i64;
    spawned: Vector<Task>;

    function new(): FutureContext {
        return FutureContext { waits: Vector.new(), deadline: maxValue<i64>(), spawned: Vector.new() };
    }

    // Poll again at a time on the monotonic clock. Zero polls at once.
    function wakeAt(self: &mut FutureContext, nanoseconds: i64): void {
        self.deadline = self.deadline.min(nanoseconds);
    }

    // Poll again when a socket can be read or written.
    function wakeOn(self: &mut FutureContext, handle: i64, read: bool, write: bool): void {
        self.waits.push(Wait { handle: handle, read: read, write: write });
    }
}

// A computation that makes progress only while it is polled. Calling an
// `async` function creates one, and dropping it cancels the work.
export struct Future<T> {
    private step: (move (&mut FutureContext) => T | null) | null;

    // Build a future from a function that returns null while it waits. The
    // function tells the context when to call it again. Without a wish it
    // runs again after other tasks made progress.
    //
    // Unsafe because the result must not refer to values the function owns.
    unsafe function fromStep(step: move (&mut FutureContext) => T | null): Future<T> {
        return Future<T> { step: Some(step) };
    }

    // Continue the work. Returns null while it is unfinished.
    function poll(self: &mut Future<T>, context: &mut FutureContext): T | null {
        const result = match (&self.step) {
            Some(step) => step(context),
            None => panic("this future has already finished"),
        };
        // The result does not refer to the function, as `fromStep` demands.
        const own = unsafe { pointerRead(&result as *const (T | null)) };
        forget(result);
        if (own.isSome()) { self.step = null; }
        return own;
    }

    function isFinished(self: &Future<T>): bool {
        return self.step == null;
    }
}
