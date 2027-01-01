// Sharing data between threads.
import {
    atomicAdd, atomicAnd, atomicCompareSwap, atomicLoad, atomicOr, atomicStore, atomicSub, atomicSwap, dropInPlace, maxValue,
    pointerWrite, requireApart,
} from "./core/intrinsics.dm";
import { AsyncIterator, Future, FutureContext, Waker } from "./core/future.dm";
import { allocate, drop, release, replace } from "./memory.dm";
import { Deque } from "./deque.dm";
import { IoError } from "./os.dm";
import { Duration, Instant } from "./time.dm";

extern "C" {
    function doom_rt_mutex_new(): *mut void;
    function doom_rt_mutex_free(mutex: *mut void): void;
    function doom_rt_mutex_lock(mutex: *mut void): bool;
    function doom_rt_mutex_unlock(mutex: *mut void): void;
    function doom_rt_condition_new(): *mut void;
    function doom_rt_condition_free(condition: *mut void): void;
    function doom_rt_condition_wait(condition: *mut void, mutex: *mut void): void;
    function doom_rt_condition_wait_for(condition: *mut void, mutex: *mut void, nanoseconds: i64): bool;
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
export struct Arc<T> implements Holder<T> {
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

extend<T extends Display> Arc<T> implements Display {
    function format(self: &Arc<T>, out: &mut String): void {
        self.get().format(out);
    }
}

extend<T extends Equal> Arc<T> implements Equal {
    function equals(self: &Arc<T>, other: &Arc<T>): bool {
        return self.get().equals(other.get());
    }
}

extend<T extends Ordered> Arc<T> implements Ordered {
    function compare(self: &Arc<T>, other: &Arc<T>): i32 {
        return self.get().compare(other.get());
    }
}

extend<T extends Hashable> Arc<T> implements Hashable {
    function hash(self: &Arc<T>, seed: u64): u64 {
        return self.get().hash(seed);
    }
}

unsafe extend<T extends ThreadSafe> Arc<T> implements ThreadSafe {}

struct Guarded<T> {
    lock: *mut void;
    value: T;
}

// Gives one thread at a time access to a value. A thread that locks it again
// before the first guard ends would wait for itself, which is a panic.
export struct Mutex<T> {
    private place: *mut Guarded<T>;

    function new(value: T): Mutex<T> {
        const place = allocate<Guarded<T>>(1);
        unsafe { pointerWrite(place, Guarded<T> { lock: doom_rt_mutex_new(), value: value }); }
        return Mutex<T> { place: place };
    }

    // Wait for access, which lasts until the guard is destroyed. A variable
    // for a reference from the guard keeps it until the variable ends.
    @caller
    function lock(self: &Mutex<T>): MutexGuard<T> {
        if (unsafe { !doom_rt_mutex_lock((*self.place).lock) }) { panic("this thread has already locked the mutex"); }
        return MutexGuard<T> { mutex: self };
    }

    // Run a function with access.
    @caller
    function with<R>(self: &Mutex<T>, change: once (&mut T) => R): R {
        requireApart(change);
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

export struct MutexGuard<T> implements Holder<T> {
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

    // Like `wait`, but at most for a time. Returns false when it is over.
    function waitFor<T>(self: &Condition, guard: &mut MutexGuard<T>, limit: Duration): bool {
        return unsafe { doom_rt_condition_wait_for(self.handle, (*guard.mutex.place).lock, limit.nanoseconds) };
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

struct Access<T> {
    turn: Mutex<Turn>;
    free: Condition;
    value: T;
}

struct Turn {
    readers: usize;
    waiting: usize;
    isWriting: bool;
}

// Lets many threads read a value at the same time, or one change it. Worth it
// when reading takes long, otherwise a `Mutex` is faster. Threads that wait
// for a change go first. A function that runs with access must not ask for
// access to the same value again.
export struct ReadWriteLock<T> {
    private place: *mut Access<T>;

    function new(value: T): ReadWriteLock<T> {
        const place = allocate<Access<T>>(1);
        const turn = Mutex.new(Turn { readers: 0, waiting: 0, isWriting: false });
        unsafe { pointerWrite(place, Access<T> { turn: turn, free: Condition.new(), value: value }); }
        return ReadWriteLock<T> { place: place };
    }

    // Run a function that reads the value.
    function read<R>(self: &ReadWriteLock<T>, use: once (&T) => R): R {
        requireApart(use);
        const access = unsafe { &*self.place };
        let turn = access.turn.lock();
        while (turn.get().isWriting || turn.get().waiting > 0) { access.free.wait(&mut turn); }
        turn.getMut().readers += 1;
        drop(turn);
        const result = use(&access.value);
        const isLast = access.turn.with((turn) => {
            turn.readers -= 1;
            return turn.readers == 0;
        });
        if (isLast) { access.free.notifyAll(); }
        return result;
    }

    // Run a function that can change the value.
    function write<R>(self: &ReadWriteLock<T>, change: once (&mut T) => R): R {
        requireApart(change);
        const access = unsafe { &*self.place };
        let turn = access.turn.lock();
        turn.getMut().waiting += 1;
        while (turn.get().isWriting || turn.get().readers > 0) { access.free.wait(&mut turn); }
        turn.getMut().waiting -= 1;
        turn.getMut().isWriting = true;
        drop(turn);
        const result = unsafe { change(&mut (*self.place).value) };
        access.turn.with((turn) => { turn.isWriting = false; });
        access.free.notifyAll();
        return result;
    }

    function drop(self: &mut ReadWriteLock<T>): void {
        unsafe {
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}

unsafe extend<T extends ThreadSafe> ReadWriteLock<T> implements ThreadSafe {}

struct Later<T> {
    // 1 once the value is there. It never changes after that.
    isReady: usize;
    turn: Mutex<bool>;
    value: T | null;
}

// A value that the first thread that needs it creates, such as a table or a
// parsed file.
export struct Once<T> {
    private place: *mut Later<T>;

    function new(): Once<T> {
        const place = allocate<Later<T>>(1);
        unsafe { pointerWrite(place, Later<T> { isReady: 0, turn: Mutex.new(false), value: null }); }
        return Once<T> { place: place };
    }

    // The value, created by the function if nobody did before. Other threads
    // wait meanwhile. The function must not ask for the same value.
    function get(self: &Once<T>, create: once () => T): &T {
        unsafe {
            if (atomicLoad(&mut (*self.place).isReady) == 0) {
                const _guard = (*self.place).turn.lock();
                if (atomicLoad(&mut (*self.place).isReady) == 0) {
                    (*self.place).value = Some(create());
                    atomicStore(&mut (*self.place).isReady, 1);
                }
            }
            return &(*self.place).value!;
        }
    }

    function drop(self: &mut Once<T>): void {
        unsafe {
            dropInPlace(self.place);
            release(self.place, 1);
        }
    }
}

unsafe extend<T extends ThreadSafe> Once<T> implements ThreadSafe {}

struct Queue<T> {
    items: Deque<T>;
    senders: usize;
    isOpen: bool;
    // Tasks that wait for a value or for space.
    receiving: Vector<Waker>;
    sending: Vector<Waker>;
}

// Remember a task, but only once however often it is polled.
function remember(tasks: &mut Vector<Waker>, context: &mut FutureContext): void {
    const waker = context.waker();
    if (!tasks.iterate().some((known) => known.isSame(&waker))) { tasks.push(waker); }
}

struct Pipe<T> {
    queue: Mutex<Queue<T>>;
    limit: usize;
    filled: Condition;
    drained: Condition;
}

// Wake tasks that waited, after the lock is free. All of them look again,
// because one may have been canceled.
function wakeAll(tasks: Vector<Waker>): void {
    for (const waker of tasks) { waker.wake(); }
}

// Create a queue that moves values between threads, and between tasks with
// `sendAsync`, `receiveAsync`, and `for await`.
export function channel<T>(): (Sender<T>, Receiver<T>) {
    return boundedChannel(maxValue<usize>());
}

// Sending waits while the queue holds `limit` values.
@caller
export function boundedChannel<T>(limit: usize): (Sender<T>, Receiver<T>) {
    assert(limit > 0, "the limit must be positive");
    const pipe = Arc.new(Pipe<T> {
        queue: Mutex.new(Queue<T> { items: Deque.new(), senders: 1, isOpen: true, receiving: Vector.new(), sending: Vector.new() }),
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
        const waiting = replace(&mut queue.getMut().receiving, Vector.new());
        drop(queue);
        pipe.filled.notifyOne();
        wakeAll(waiting);
        return Ok();
    }

    // Like `send`, but other tasks run while the queue is full.
    function sendAsync(self: &Sender<T>, value: T): Future<Result<void, T>> {
        let pending = Some(value);
        return unsafe {
            Future.fromStep(move (context) => {
                const pipe = self.pipe.get();
                let waiting = Vector.new();
                const result = pipe.queue.with((queue): Result<void, T> | null => {
                    if (!queue.isOpen) { return Err(pending.take()!); }
                    if (queue.items.length >= pipe.limit) {
                        remember(&mut queue.sending, context);
                        return null;
                    }
                    queue.items.pushBack(pending.take()!);
                    waiting = replace(&mut queue.receiving, Vector.new());
                    return Ok();
                });
                if (result.isSome()) { pipe.filled.notifyOne(); }
                wakeAll(waiting);
                return result;
            })
        };
    }

    // Create another sender for the same receiver.
    function share(self: &Sender<T>): Sender<T> {
        self.pipe.get().queue.with((queue) => { queue.senders += 1; });
        return Sender<T> { pipe: self.pipe.share() };
    }

    function drop(self: &mut Sender<T>): void {
        const pipe = self.pipe.get();
        const waiting = pipe.queue.with((queue) => {
            queue.senders -= 1;
            return replace(&mut queue.receiving, Vector.new());
        });
        pipe.filled.notifyAll();
        wakeAll(waiting);
    }
}

export struct Receiver<T> implements Iterator<T>, AsyncIterator<T> {
    private pipe: Arc<Pipe<T>>;

    // Wait for a value. Returns null after every sender is gone and the
    // queue is empty.
    function receive(self: &Receiver<T>): T | null {
        const pipe = self.pipe.get();
        let queue = pipe.queue.lock();
        while (queue.get().items.isEmpty() && queue.get().senders > 0) { pipe.filled.wait(&mut queue); }
        const value = queue.getMut().items.popFront();
        const waiting = replace(&mut queue.getMut().sending, Vector.new());
        drop(queue);
        pipe.drained.notifyOne();
        wakeAll(waiting);
        return value;
    }

    // Like `receive`, but fails with `TimedOut` when no value arrives in time.
    function receiveWithin(self: &Receiver<T>, limit: Duration): Result<T | null, IoError> {
        const pipe = self.pipe.get();
        const start = Instant.now();
        let queue = pipe.queue.lock();
        while (queue.get().items.isEmpty() && queue.get().senders > 0) {
            const left = limit.minus(start.elapsed());
            if (left.nanoseconds <= 0) { return Err(IoError.TimedOut); }
            const _ = pipe.filled.waitFor(&mut queue, left);
        }
        const value = queue.getMut().items.popFront();
        const waiting = replace(&mut queue.getMut().sending, Vector.new());
        drop(queue);
        pipe.drained.notifyOne();
        wakeAll(waiting);
        return Ok(value);
    }

    // Return null at once when no value is ready.
    function tryReceive(self: &Receiver<T>): T | null {
        const pipe = self.pipe.get();
        const (value, waiting) = pipe.queue.with((queue) => {
            return (queue.items.popFront(), replace(&mut queue.sending, Vector.new()));
        });
        pipe.drained.notifyOne();
        wakeAll(waiting);
        return value;
    }

    // Like `receive`, but other tasks run meanwhile.
    function receiveAsync(self: &Receiver<T>): Future<T | null> {
        return unsafe {
            Future.fromStep(move (context) => {
                const pipe = self.pipe.get();
                let waiting = Vector.new();
                const result = pipe.queue.with((queue): (T | null) | null => {
                    const value = queue.items.popFront();
                    waiting = replace(&mut queue.sending, Vector.new());
                    if (value.isSome() || queue.senders == 0) { return Some(value); }
                    remember(&mut queue.receiving, context);
                    return null;
                });
                if (result.isSome()) { pipe.drained.notifyOne(); }
                wakeAll(waiting);
                return result;
            })
        };
    }

    function next(self: &mut Receiver<T>): T | null {
        return self.receive();
    }

    function nextAsync(self: &mut Receiver<T>): Future<T | null> {
        return self.receiveAsync();
    }

    function drop(self: &mut Receiver<T>): void {
        const pipe = self.pipe.get();
        const waiting = pipe.queue.with((queue) => {
            queue.isOpen = false;
            queue.items.clear();
            return replace(&mut queue.sending, Vector.new());
        });
        pipe.drained.notifyAll();
        wakeAll(waiting);
    }
}
