// The contract between async functions and the code that runs them.
import { dropInPlace, forget, maxValue, panic, pointerRead, pointerWrite, requireStatic } from "./intrinsics.dm";
import { allocate, release } from "../memory.dm";
import { Vector } from "../vector.dm";

extern "C" {
    function doom_rt_events_share(events: *mut void): *mut void;
    function doom_rt_events_free(events: *mut void): void;
    function doom_rt_events_wake(events: *mut void, task: u64): void;
}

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

// Lets a task continue that waits for something other than a socket or the
// time. Any thread can use it.
export struct Waker {
    private events: *mut void;
    private task: u64;

    // The task is polled again. It may already be finished, which is no error.
    function wake(self: &Waker): void {
        unsafe { doom_rt_events_wake(self.events, self.task); }
    }

    // Whether both wake the same task.
    function isSame(self: &Waker, other: &Waker): bool {
        return self.events == other.events && self.task == other.task;
    }

    function drop(self: &mut Waker): void {
        unsafe { doom_rt_events_free(self.events); }
    }
}

unsafe extend Waker implements ThreadSafe {}

// Gives items that take a while to arrive. `for await` loops over them, and the
// result is null after the last one.
export interface AsyncIterator<T> {
    function nextAsync(self: &mut Self): Future<T | null>;
}

// Collects what the polled futures wait for.
export struct FutureContext {
    waits: Vector<Wait>;
    // Earliest wake-up on the monotonic clock in nanoseconds, or the largest value.
    deadline: i64;
    spawned: Vector<Task>;
    // The executor and its name for the current task.
    events: *mut void;
    task: u64;
    // Somebody promised to wake the task.
    awaitsWaker: bool;

    // Without an executor, wakers have no effect.
    function new(): FutureContext {
        return FutureContext {
            waits: Vector.new(), deadline: maxValue<i64>(), spawned: Vector.new(),
            events: 0 as *mut void, task: 0, awaitsWaker: false,
        };
    }

    // Poll again at a time on the monotonic clock. Zero polls at once.
    function wakeAt(self: &mut FutureContext, nanoseconds: i64): void {
        self.deadline = self.deadline.min(nanoseconds);
    }

    // Poll again when a socket can be read or written.
    function wakeOn(self: &mut FutureContext, handle: i64, read: bool, write: bool): void {
        self.waits.push(Wait { handle: handle, read: read, write: write });
    }

    // Poll again when somebody calls `wake` on the result.
    function waker(self: &mut FutureContext): Waker {
        self.awaitsWaker = true;
        return Waker { events: unsafe { doom_rt_events_share(self.events) }, task: self.task };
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
