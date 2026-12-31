// Sharing data between threads.
import {
    atomicAdd, atomicAnd, atomicCompareSwap, atomicLoad, atomicOr, atomicStore, atomicSub, atomicSwap, dropInPlace, maxValue,
    pointerWrite,
} from "./core/intrinsics.dm";
import { allocate, release } from "./memory.dm";
import { Deque } from "./deque.dm";

extern "C" {
    function doom_rt_mutex_new(): *mut void;
    function doom_rt_mutex_free(mutex: *mut void): void;
    function doom_rt_mutex_lock(mutex: *mut void): void;
    function doom_rt_mutex_unlock(mutex: *mut void): void;
    function doom_rt_condition_new(): *mut void;
    function doom_rt_condition_free(condition: *mut void): void;
    function doom_rt_condition_wait(condition: *mut void, mutex: *mut void): void;
    function doom_rt_condition_notify(condition: *mut void, all: bool): void;
}

// An integer that threads can change together. Every operation is
// sequentially consistent.
export struct Atomic<T> {
    private value: T;

    function new(value: T): Atomic<T> {
        return Atomic<T> { value: value };
    }

    private function place(self: &Atomic<T>): *mut T {
        return &self.value as *const T as *mut T;
    }

    function load(self: &Atomic<T>): T {
        return unsafe { atomicLoad(self.place() as *const T) };
    }

    function store(self: &Atomic<T>, value: T): void {
        unsafe { atomicStore(self.place(), value); }
    }

    // Store a value and return the old one.
    function swap(self: &Atomic<T>, value: T): T {
        return unsafe { atomicSwap(self.place(), value) };
    }

    // The changes below return the old value and wrap on overflow.
    function add(self: &Atomic<T>, value: T): T {
        return unsafe { atomicAdd(self.place(), value) };
    }

    function subtract(self: &Atomic<T>, value: T): T {
        return unsafe { atomicSub(self.place(), value) };
    }

    function and(self: &Atomic<T>, value: T): T {
        return unsafe { atomicAnd(self.place(), value) };
    }

    function or(self: &Atomic<T>, value: T): T {
        return unsafe { atomicOr(self.place(), value) };
    }

    // Store a value if the current one is as expected. Returns the old value,
    // which equals `expected` on success.
    function compareSwap(self: &Atomic<T>, expected: T, value: T): T {
        return unsafe { atomicCompareSwap(self.place(), expected, value) };
    }

    // Keeps the value from being copied by accident.
    function drop(self: &mut Atomic<T>): void {}
}

struct Counted<T> {
    owners: usize;
    value: T;
}

// Shares a value between owners on any thread. The last owner destroys it.
export struct Arc<T> {
    private place: *mut Counted<T>;

    function new(value: T): Arc<T> {
        const place = allocate<Counted<T>>(1);
        unsafe { pointerWrite(place, Counted<T> { owners: 1, value: value }); }
        return Arc<T> { place: place };
    }

    // Create another owner of the same value.
    function share(self: &Arc<T>): Arc<T> {
        unsafe { atomicAdd(&mut (*self.place).owners, 1); }
        return Arc<T> { place: self.place };
    }

    function get(self: &Arc<T>): &T {
        return unsafe { &(*self.place).value };
    }

    function drop(self: &mut Arc<T>): void {
        unsafe {
            if (atomicSub(&mut (*self.place).owners, 1) != 1) { return; }
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}

unsafe extend<T extends ThreadSafe> Arc<T> implements ThreadSafe {}

struct Guarded<T> {
    lock: *mut void;
    value: T;
}

// Gives one thread at a time access to a value. Locking twice on one thread
// deadlocks.
export struct Mutex<T> {
    private place: *mut Guarded<T>;

    function new(value: T): Mutex<T> {
        const place = allocate<Guarded<T>>(1);
        unsafe { pointerWrite(place, Guarded<T> { lock: doom_rt_mutex_new(), value: value }); }
        return Mutex<T> { place: place };
    }

    // Wait for access, which lasts until the guard is destroyed.
    function lock(self: &Mutex<T>): MutexGuard<T> {
        unsafe { doom_rt_mutex_lock((*self.place).lock); }
        return MutexGuard<T> { mutex: self };
    }

    // Run a function with access.
    function with<R>(self: &Mutex<T>, change: (&mut T) => R): R {
        const _guard = self.lock();
        // Not by way of the guard, so that the compiler sees which value keeps
        // the references that the function stores.
        return unsafe { change(&mut (*self.place).value) };
    }

    function drop(self: &mut Mutex<T>): void {
        unsafe {
            doom_rt_mutex_free((*self.place).lock);
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}

unsafe extend<T extends ThreadSafe> Mutex<T> implements ThreadSafe {}

export struct MutexGuard<T> {
    private mutex: &Mutex<T>;

    function get(self: &MutexGuard<T>): &T {
        return unsafe { &(*self.mutex.place).value };
    }

    function getMut(self: &mut MutexGuard<T>): &mut T {
        return unsafe { &mut (*self.mutex.place).value };
    }

    function set(self: &mut MutexGuard<T>, value: T): void {
        *self.getMut() = value;
    }

    function drop(self: &mut MutexGuard<T>): void {
        unsafe { doom_rt_mutex_unlock((*self.mutex.place).lock); }
    }
}

// Lets threads wait until another thread changes a guarded value.
export struct Condition {
    private handle: *mut void;

    function new(): Condition {
        return Condition { handle: unsafe { doom_rt_condition_new() } };
    }

    // Release the lock while waiting. Wakeups can be spurious, so call this
    // in a loop that tests the awaited state.
    function wait<T>(self: &Condition, guard: &mut MutexGuard<T>): void {
        unsafe { doom_rt_condition_wait(self.handle, (*guard.mutex.place).lock); }
    }

    function notifyOne(self: &Condition): void {
        unsafe { doom_rt_condition_notify(self.handle, false); }
    }

    function notifyAll(self: &Condition): void {
        unsafe { doom_rt_condition_notify(self.handle, true); }
    }

    function drop(self: &mut Condition): void {
        unsafe { doom_rt_condition_free(self.handle); }
    }
}

unsafe extend Condition implements ThreadSafe {}

struct Queue<T> {
    items: Deque<T>;
    senders: usize;
    isOpen: bool;
}

struct Pipe<T> {
    queue: Mutex<Queue<T>>;
    limit: usize;
    filled: Condition;
    drained: Condition;
}

// Create a queue that moves values between threads.
export function channel<T>(): (Sender<T>, Receiver<T>) {
    return boundedChannel(maxValue<usize>());
}

// Sending waits while the queue holds `limit` values.
@caller
export function boundedChannel<T>(limit: usize): (Sender<T>, Receiver<T>) {
    assert(limit > 0, "the limit must be positive");
    const pipe = Arc.new(Pipe<T> {
        queue: Mutex.new(Queue<T> { items: Deque.new(), senders: 1, isOpen: true }),
        limit: limit,
        filled: Condition.new(),
        drained: Condition.new(),
    });
    return (Sender<T> { pipe: pipe.share() }, Receiver<T> { pipe: pipe });
}

export struct Sender<T> {
    private pipe: Arc<Pipe<T>>;

    // Returns the value when the receiver is gone.
    function send(self: &Sender<T>, value: T): Result<void, T> {
        const pipe = self.pipe.get();
        let queue = pipe.queue.lock();
        while (queue.get().isOpen && queue.get().items.length >= pipe.limit) { pipe.drained.wait(&mut queue); }
        if (!queue.get().isOpen) { return Err(value); }
        queue.getMut().items.pushBack(value);
        pipe.filled.notifyOne();
        return Ok();
    }

    // Create another sender for the same receiver.
    function share(self: &Sender<T>): Sender<T> {
        self.pipe.get().queue.with((queue) => { queue.senders += 1; });
        return Sender<T> { pipe: self.pipe.share() };
    }

    function drop(self: &mut Sender<T>): void {
        const pipe = self.pipe.get();
        pipe.queue.with((queue) => { queue.senders -= 1; });
        pipe.filled.notifyAll();
    }
}

export struct Receiver<T> implements Iterator<T> {
    private pipe: Arc<Pipe<T>>;

    // Wait for a value. Returns null after every sender is gone and the
    // queue is empty.
    function receive(self: &Receiver<T>): T | null {
        const pipe = self.pipe.get();
        let queue = pipe.queue.lock();
        while (queue.get().items.isEmpty() && queue.get().senders > 0) { pipe.filled.wait(&mut queue); }
        const value = queue.getMut().items.popFront();
        pipe.drained.notifyOne();
        return value;
    }

    // Return null at once when no value is ready.
    function tryReceive(self: &Receiver<T>): T | null {
        const pipe = self.pipe.get();
        const value = pipe.queue.with((queue) => queue.items.popFront());
        pipe.drained.notifyOne();
        return value;
    }

    function next(self: &mut Receiver<T>): T | null {
        return self.receive();
    }

    function drop(self: &mut Receiver<T>): void {
        const pipe = self.pipe.get();
        pipe.queue.with((queue) => {
            queue.isOpen = false;
            queue.items.clear();
        });
        pipe.drained.notifyAll();
    }
}
