// Runs async functions and combines futures. One thread runs all tasks of an
// executor, and tasks give way to each other where they await something.
import { AsyncIterator, Task, Waker } from "./core/future.dm";
import { maxValue, requireStatic } from "./core/intrinsics.dm";
import { LineBuffer } from "./core/lines.dm";
import { Cell, Rc, Weak } from "./box.dm";
import { Heap } from "./heap.dm";
import { drop, replace } from "./memory.dm";
import { TcpListener, TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { Arc, channel, Mutex, Sender } from "./sync.dm";
import { Thread } from "./thread.dm";
import { Duration, Instant } from "./time.dm";

extern "C" {
    function doom_rt_time(monotonic: bool): i64;
    function doom_rt_events_new(): *mut void;
    function doom_rt_events_free(events: *mut void): void;
    function doom_rt_events_wake(events: *mut void, task: u64): void;
    function doom_rt_events_watch(events: *mut void, handle: i64, interest: u32, task: u64): void;
    function doom_rt_events_wait(events: *mut void, tasks: *mut u64, limit: usize, nanoseconds: i64): i64;
}

function now(): i64 {
    return unsafe { doom_rt_time(true) };
}

const NEVER: i64 = 9223372036854775807;
// How long tasks can run before the executor asks the system for events again,
// in nanoseconds. Asking takes longer than most tasks need to continue.
const PATIENCE: i64 = 50000;

// A time at which a task continues, the earliest first.
struct Alarm implements Ordered {
    time: i64;
    task: usize;

    function compare(self: &Alarm, other: &Alarm): i32 {
        return other.time.compare(&self.time);
    }
}

// What the executor knows about a task.
struct Slot {
    // Null for the future of `run` itself, and for places without a task.
    task: Task | null;
    // When the task wants to continue, and the earliest alarm that is set.
    deadline: i64;
    alarm: i64;
    // The task is in the queue of those that can continue.
    isQueued: bool;
    // The task told nobody what it waits for.
    isIdle: bool;
}

struct Executor {
    events: *mut void;
    slots: Vector<Slot>;
    free: Vector<usize>;
    queue: Vector<usize>;
    alarms: Heap<Alarm>;
    idle: usize;
    // When the system was asked for events.
    asked: i64;

    function new(): Executor {
        const events = unsafe { doom_rt_events_new() };
        if (events as usize == 0) { panic("the system has no more events"); }
        return Executor {
            events: events, slots: Vector.new(), free: Vector.new(), queue: Vector.new(), alarms: Heap.new(), idle: 0, asked: 0,
        };
    }

    function add(self: &mut Executor, task: Task | null): void {
        const slot = Slot { task: task, deadline: NEVER, alarm: NEVER, isQueued: false, isIdle: false };
        const place = self.free.pop();
        const index = place ?? self.slots.length;
        if (place == null) { self.slots.push(slot); } else { self.slots[index] = slot; }
        self.enqueue(index);
    }

    function enqueue(self: &mut Executor, index: usize): void {
        // Events can arrive after the end of their task.
        if (index >= self.slots.length || self.slots[index].isQueued) { return; }
        self.slots[index].isQueued = true;
        self.queue.push(index);
    }

    function start(self: &mut Executor, index: usize): FutureContext {
        const slot = &mut self.slots[index];
        slot.isQueued = false;
        slot.deadline = NEVER;
        if (slot.isIdle) {
            slot.isIdle = false;
            self.idle -= 1;
        }
        let context = FutureContext.new();
        context.events = self.events;
        context.task = index as u64;
        return context;
    }

    // Remember what a task waits for after it was polled.
    function finish(self: &mut Executor, index: usize, given: FutureContext, isDone: bool): void {
        let context = given;
        // Others that wait without a wish may depend on this progress.
        if (self.idle > 0) {
            for (const i of 0..self.slots.length) { if (self.slots[i].isIdle && i != index) { self.enqueue(i); } }
        }
        for (const task of replace(&mut context.spawned, Vector.new()).intoIterator()) { self.add(Some(task)); }
        if (isDone) {
            self.slots[index].task = null;
            self.free.push(index);
            return;
        }
        for (const wait of &context.waits) {
            const interest: u32 = (wait.read ? 1 : 0) + (wait.write ? 2 : 0);
            unsafe { doom_rt_events_watch(self.events, wait.handle, interest, index as u64); }
        }
        if (context.deadline != NEVER) { self.setAlarm(index, context.deadline); }
        else if (context.waits.isEmpty() && !context.awaitsWaker) {
            self.slots[index].isIdle = true;
            self.idle += 1;
        }
    }

    // A task has one alarm. One that rings too early is set again.
    function setAlarm(self: &mut Executor, index: usize, time: i64): void {
        const slot = &mut self.slots[index];
        slot.deadline = time;
        if (time <= 0) {
            self.enqueue(index);
        } else if (time < slot.alarm) {
            slot.alarm = time;
            self.alarms.push(Alarm { time: time, task: index });
        }
    }

    // Queue the tasks whose time has come.
    function ring(self: &mut Executor): void {
        if (self.alarms.isEmpty()) { return; }
        const time = now();
        while (self.alarms.peek() != null && self.alarms.peek()!.time <= time) {
            const alarm = self.alarms.pop()!;
            const slot = &mut self.slots[alarm.task];
            // Replaced by an earlier one.
            if (slot.alarm != alarm.time) { continue; }
            slot.alarm = NEVER;
            if (slot.deadline <= time) { self.enqueue(alarm.task); }
            else if (slot.deadline != NEVER) { self.setAlarm(alarm.task, slot.deadline); }
        }
    }

    // Queue the tasks that can continue, and wait when there are none.
    function wait(self: &mut Executor): void {
        self.ring();
        let limit: i64 = 0;
        if (self.queue.isEmpty()) {
            const next = self.alarms.peek();
            limit = next == null ? -1 : (next!.time - now()).max(0);
            if (next == null && self.idle == self.slots.length - self.free.length) { panic("every task waits for another one"); }
        } else {
            const time = now();
            if (time - self.asked < PATIENCE) { return; }
            self.asked = time;
        }
        let tasks: [u64; 256] = [0; 256];
        const count = unsafe { doom_rt_events_wait(self.events, &mut tasks[0], 256, limit) };
        for (const task of tasks[..count as usize]) { self.enqueue(*task as usize); }
        if (limit != 0) { self.ring(); }
    }

    function drop(self: &mut Executor): void {
        unsafe { doom_rt_events_free(self.events); }
    }
}

// Run a future to its end and return its result. Tasks from `spawn` run at
// the same time, and those that are unfinished at the end are canceled.
export function run<T>(future: Future<T>): T {
    let main = future;
    let executor = Executor.new();
    executor.add(null);
    while (true) {
        for (const index of replace(&mut executor.queue, Vector.new()).intoIterator()) {
            if (index == 0) {
                let context = executor.start(0);
                const result = main.poll(&mut context);
                if (result.isSome()) { return result!; }
                executor.finish(0, context, false);
                continue;
            }
            let task = executor.slots[index].task.take();
            if (task == null) {
                executor.slots[index].isQueued = false;
                continue;
            }
            let context = executor.start(index);
            const isDone = task!.poll(&mut context);
            if (!isDone) { executor.slots[index].task = task; }
            executor.finish(index, context, isDone);
        }
        executor.wait();
    }
}

// What a spawned task and its handle share.
struct Progress<T> {
    work: Cell<Future<T> | null>;
    result: Cell<T | null>;
    isCanceled: Cell<bool>;
    isFinished: Cell<bool>;
    // Wake the task itself, and the one that waits for its result.
    runner: Cell<Waker | null>;
    watcher: Cell<Waker | null>;
}

// A task that runs next to others. It also runs to its end without this handle.
export struct Spawned<T> {
    private progress: Rc<Progress<T>>;

    // Wait for the result. Panics if the task was canceled.
    function join(self: Spawned<T>): Future<T> {
        return unsafe {
            Future.fromStep(move (context) => {
                const result = self.progress.result.replace(null);
                if (result.isSome()) { return result; }
                if (self.progress.isCanceled.get()) { panic("the task was canceled"); }
                self.progress.watcher.set(context.waker());
                return null;
            })
        };
    }

    // Stop the task where it waits, and destroy what it owns.
    function cancel(self: &Spawned<T>): void {
        if (self.isFinished()) { return; }
        self.progress.isCanceled.set(true);
        self.progress.isFinished.set(true);
        // A task that cancels itself still runs until it waits.
        self.progress.work.set(null);
        for (const waker of [self.progress.runner.replace(null), self.progress.watcher.replace(null)]) {
            if (waker.isSome()) { waker!.wake(); }
        }
    }

    // Whether there is nothing left to do, because of the end or `cancel`.
    function isFinished(self: &Spawned<T>): bool {
        return self.progress.isFinished.get();
    }
}

// Start a task that runs next to the current one: `await spawn(work());`. The
// handle gives its result later:
//
//     const task = await spawn(load());
//     const page = await task.join();
export function spawn<T>(future: Future<T>): Future<Spawned<T>> {
    requireStatic(&future);
    const progress = Rc.new(Progress<T> {
        work: Cell.new(Some(future)), result: Cell.new(null), isCanceled: Cell.new(false), isFinished: Cell.new(false),
        runner: Cell.new(null), watcher: Cell.new(null),
    });
    let handle = Some(Spawned<T> { progress: progress.share() });
    let task = Some(Task.new(unsafe { Future.fromStep(move (context) => advance(&progress, context)) }));
    return unsafe {
        Future.fromStep(move (context) => {
            context.spawned.push(task.take()!);
            return handle.take();
        })
    };
}

// Continue the work of a spawned task.
function advance<T>(progress: &Rc<Progress<T>>, context: &mut FutureContext): void | null {
    let work = progress.work.replace(null) ?? return Some();
    const result = work.poll(context);
    if (result.isSome()) {
        progress.isFinished.set(true);
        progress.result.set(result);
        const watcher = progress.watcher.replace(null);
        if (watcher != null) { watcher!.wake(); }
        return Some();
    }
    if (progress.isCanceled.get()) { return Some(); }
    // The wish for a waker belongs to the work.
    if (!progress.runner.update((waker) => waker.isSome())) {
        const awaitsWaker = context.awaitsWaker;
        progress.runner.set(context.waker());
        context.awaitsWaker = awaitsWaker;
    }
    progress.work.set(work);
    return null;
}

// Let other tasks run.
export function yieldNow(): Future<void> {
    let waited = false;
    return unsafe {
        Future.fromStep(move (context) => {
            if (waited) { return Some(); }
            waited = true;
            context.wakeAt(0);
            return null;
        })
    };
}

export function sleep(duration: Duration): Future<void> {
    let deadline: i64 = -1;
    return unsafe {
        Future.fromStep(move (context) => {
            if (deadline < 0) { deadline = now().saturatingAdd(duration.nanoseconds); }
            if (now() >= deadline) { return Some(); }
            context.wakeAt(deadline);
            return null;
        })
    };
}

// Run two futures at the same time.
export function both<A, B>(left: Future<A>, right: Future<B>): Future<(A, B)> {
    let (first, second) = (left, right);
    let a: A | null = null;
    let b: B | null = null;
    return unsafe {
        Future.fromStep(move (context) => {
            if (a == null) { a = first.poll(context); }
            if (b == null) { b = second.poll(context); }
            if (a == null || b == null) { return null; }
            return Some((a.take()!, b.take()!));
        })
    };
}

// Run futures at the same time and collect their results in order.
export function all<T>(futures: Vector<Future<T>>): Future<Vector<T>> {
    let items = futures;
    let results = Vector<T | null>.new();
    for (const _ of 0..items.length) { results.push(null); }
    return unsafe {
        Future.fromStep(move (context) => {
            let finished = true;
            for (const i of 0..items.length) {
                if (results[i].isSome()) { continue; }
                results[i] = items[i].poll(context);
                if (results[i].isNone()) { finished = false; }
            }
            if (!finished) { return null; }
            let out = Vector<T>.withCapacity(results.length);
            for (const i of 0..results.length) { out.push(results[i].take()!); }
            return Some(out);
        })
    };
}

// Run futures without a value at the same time until all of them are done.
export function allDone(futures: Vector<Future<void>>): Future<void> {
    let items = futures;
    return unsafe {
        Future.fromStep(move (context) => {
            let at = 0;
            while (at < items.length) {
                if (items[at].poll(context).isSome()) { const _ = items.swapRemove(at); } else { at += 1; }
            }
            return items.isEmpty() ? Some() : null;
        })
    };
}

// The result of the future that finishes first. The others are canceled.
export function race<T>(futures: Vector<Future<T>>): Future<T> {
    let items = futures;
    return unsafe {
        Future.fromStep(move (context) => {
            for (const i of 0..items.length) {
                const result = items[i].poll(context);
                if (result.isSome()) {
                    items.clear();
                    return result;
                }
            }
            return null;
        })
    };
}

// Cancel a future that takes too long and return null.
export function timeout<T>(future: Future<T>, limit: Duration): Future<T | null> {
    let work = future;
    let deadline: i64 = -1;
    return unsafe {
        Future.fromStep(move (context) => {
            if (deadline < 0) { deadline = now().saturatingAdd(limit.nanoseconds); }
            const result = work.poll(context);
            if (result.isSome()) { return Some(result); }
            if (now() >= deadline) { return Some(None); }
            context.wakeAt(deadline);
            return null;
        })
    };
}

// Wait until a socket can be read or written.
function ready(handle: i64, write: bool): Future<void> {
    let waited = false;
    return unsafe {
        Future.fromStep(move (context) => {
            if (waited) { return Some(); }
            waited = true;
            context.wakeOn(handle, !write, write);
            return null;
        })
    };
}

// Something that bytes come from while other tasks run.
export interface AsyncReader {
    // Append up to `limit` bytes and return the count. Zero means the end.
    function read(self: &mut Self, limit: usize, out: &mut Vector<u8>): Future<Result<usize, IoError>>;
}

// Something that takes bytes while other tasks run.
export interface AsyncWriter {
    // Write every byte.
    function write(self: &mut Self, bytes: []u8): Future<Result<void, IoError>>;

    function writeText(self: &mut Self, text: str): Future<Result<void, IoError>> {
        return self.write(text.bytes());
    }
}

// Reads lines or exact counts of bytes like `BufferedReader` of `std/io`:
// `for await (const line of AsyncBufferedReader.new(stream)) { ... }`. Each line is
// a `Result`.
export struct AsyncBufferedReader<R extends AsyncReader> {
    private source: R;
    private buffer: LineBuffer;
    private ended: bool;
    private failed: bool;

    function new(source: R): AsyncBufferedReader<R> {
        return AsyncBufferedReader.withLimit(source, maxValue<usize>());
    }

    // A longer line is an `InvalidData` error. Use this for senders that you do not
    // trust, who could fill the memory with a line that never ends.
    function withLimit(source: R, limit: usize): AsyncBufferedReader<R> {
        return AsyncBufferedReader { source: source, buffer: LineBuffer.new(limit), ended: false, failed: false };
    }

    // What it reads from, for example to answer on the same connection. Bytes that
    // are in the buffer are no longer there.
    function inner(self: &mut AsyncBufferedReader<R>): &mut R {
        return &mut self.source;
    }

    // Read another piece, and return false at the end.
    private async function fill(self: &mut AsyncBufferedReader<R>): Result<bool, IoError> {
        if (self.ended) { return Ok(false); }
        self.buffer.compact();
        const count = await self.source.read(65536, &mut self.buffer.bytes);
        self.failed = count.isErr();
        self.ended = count? == 0;
        return Ok(!self.ended);
    }

    // The next line without its ending, or null at the end. Nothing is lost when
    // the future is canceled, for example by `timeout`.
    async function readLine(self: &mut AsyncBufferedReader<R>): Result<String | null, IoError> {
        while (true) {
            const line = self.buffer.takeLine(self.ended)?;
            if (line != null || !(await self.fill())? && self.buffer.rest().isEmpty()) { return Ok(line); }
        }
    }

    // Exactly `count` bytes, or null at the end. An end in the middle of them is an
    // `InvalidData` error.
    async function readExactly(self: &mut AsyncBufferedReader<R>, count: usize): Result<Vector<u8> | null, IoError> {
        while (true) {
            const bytes = self.buffer.takeExactly(count);
            if (bytes != null) { return Ok(bytes); }
            if ((await self.fill())?) { continue; }
            return self.buffer.rest().isEmpty() ? Ok(null) : Err(IoError.InvalidData);
        }
    }
}

extend<R extends AsyncReader> AsyncBufferedReader<R> implements AsyncReader {
    async function read(self: &mut AsyncBufferedReader<R>, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        if (self.buffer.rest().isEmpty()) { return await self.source.read(limit, out); }
        return Ok(self.buffer.takeSome(limit, out));
    }
}

extend<R extends AsyncReader> AsyncBufferedReader<R> implements AsyncIterator<Result<String, IoError>> {
    async function nextAsync(self: &mut AsyncBufferedReader<R>): Result<String, IoError> | null {
        if (self.failed || self.buffer.isTooLong) { return null; }
        return match (await self.readLine()) {
            Ok(null) => null,
            Ok(Some(line)) => Ok(line),
            Err(error) => Err(error),
        };
    }
}

// Gives the time at a steady pace, see `every`.
export struct Ticks implements AsyncIterator<Instant> {
    private pace: i64;
    private due: i64;

    async function nextAsync(self: &mut Ticks): Instant | null {
        await sleep(Duration.fromNanoseconds(self.due - now()));
        // Ticks that were missed are left out.
        const late = (now() - self.due).max(0);
        self.due += self.pace * (late / self.pace + 1);
        return Instant.now();
    }
}

// Do something again and again: `for await (const _ of every(Duration.fromSeconds(1)))`.
// The first time is after one duration. Slow work does not move the later times.
export function every(pace: Duration): Ticks {
    const step = pace.nanoseconds.max(1);
    return Ticks { pace: step, due: now().saturatingAdd(step) };
}

// A listener whose `accept` lets other tasks run. `for await` loops over the
// connections, each of which is a `Result`.
export struct AsyncListener implements AsyncIterator<Result<AsyncStream, IoError>> {
    private inner: Arc<TcpListener>;

    function bind(host: str, port: u16): Result<AsyncListener, IoError> {
        return AsyncListener.from(TcpListener.bind(host, port)?);
    }

    function from(listener: TcpListener): Result<AsyncListener, IoError> {
        listener.setBlocking(false)?;
        return Ok(AsyncListener { inner: Arc.new(listener) });
    }

    // Accept connections of the same address in another task or thread.
    function share(self: &AsyncListener): AsyncListener {
        return AsyncListener { inner: self.inner.share() };
    }

    function port(self: &AsyncListener): Result<u16, IoError> {
        return self.inner.get().port();
    }

    async function accept(self: &AsyncListener): Result<AsyncStream, IoError> {
        while (true) {
            const result = self.inner.get().accept();
            if (!wouldBlock(&result)) { return AsyncStream.from(result?); }
            await ready(self.inner.get().handle, false);
        }
    }

    async function nextAsync(self: &mut AsyncListener): Result<AsyncStream, IoError> | null {
        return await self.accept();
    }

    // Wait until somebody connects, unless another task is faster.
    function ready(self: &AsyncListener): Future<void> {
        return ready(self.inner.get().handle, false);
    }
}

// A connection whose reads and writes let other tasks run.
export struct AsyncStream implements AsyncReader, AsyncWriter {
    private inner: TcpStream;

    function from(stream: TcpStream): Result<AsyncStream, IoError> {
        let inner = stream;
        inner.setBlocking(false)?;
        return Ok(AsyncStream { inner: inner });
    }

    // Resolving the name and connecting blocks all tasks. Prefer
    // `connectWithin`, which does not.
    function connect(host: str, port: u16): Result<AsyncStream, IoError> {
        return AsyncStream.from(TcpStream.connect(host, port)?);
    }

    // Connect within a time, which includes looking up the name. Other tasks
    // run meanwhile.
    async function connectWithin(host: str, port: u16, limit: Duration): Result<AsyncStream, IoError> {
        const name = host.toString();
        const attempt = inThread(move () => TcpStream.connectWithin(&name, port, limit));
        const stream = ((await timeout(attempt, limit)).okOr(IoError.TimedOut)?)?;
        return AsyncStream.from(stream?);
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    async function read(self: &mut AsyncStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        while (true) {
            const result = self.inner.read(limit, out);
            if (!wouldBlock(&result)) { return result; }
            await ready(self.inner.handle, false);
        }
    }

    // The socket, for libraries that use it themselves.
    function handle(self: &AsyncStream): i64 {
        return self.inner.handle;
    }

    // Wait until the socket has something to read, or room for writing.
    function ready(self: &AsyncStream, write: bool): Future<void> {
        return ready(self.inner.handle, write);
    }

    // Append what has already arrived, or fail with `WouldBlock`.
    function tryRead(self: &mut AsyncStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        return self.inner.read(limit, out);
    }

    // Write what fits, or fail with `WouldBlock`.
    function tryWrite(self: &mut AsyncStream, bytes: []u8): Result<usize, IoError> {
        return self.inner.writeSome(bytes);
    }

    // Write every byte.
    async function write(self: &mut AsyncStream, bytes: []u8): Result<void, IoError> {
        let rest = bytes;
        while (rest.length > 0) {
            const result = self.inner.writeSome(rest);
            if (wouldBlock(&result)) {
                await ready(self.inner.handle, true);
                continue;
            }
            rest = rest[result?..];
        }
        return Ok();
    }

    // Tell the peer that no more data follows.
    function finish(self: &mut AsyncStream): Result<void, IoError> {
        return self.inner.finish();
    }

    // Read in one task and write in another. The connection closes when both
    // parts are gone.
    function split(self: AsyncStream): (ReadHalf, WriteHalf) {
        const stream = Rc.new(Cell.new(self));
        return (ReadHalf { stream: stream.share() }, WriteHalf { stream: stream });
    }
}

// The part of an `AsyncStream` that reads.
export struct ReadHalf implements AsyncReader {
    private stream: Rc<Cell<AsyncStream>>;

    async function read(self: &mut ReadHalf, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        while (true) {
            const result = self.stream.update((stream) => stream.tryRead(limit, out));
            if (!wouldBlock(&result)) { return result; }
            await ready(self.stream.update((stream) => stream.handle()), false);
        }
    }
}

// The part of an `AsyncStream` that writes. Without it, the peer learns that no
// more data follows.
export struct WriteHalf implements AsyncWriter {
    private stream: Rc<Cell<AsyncStream>>;

    async function write(self: &mut WriteHalf, bytes: []u8): Result<void, IoError> {
        let rest = bytes;
        while (rest.length > 0) {
            const result = self.stream.update((stream) => stream.tryWrite(rest));
            if (wouldBlock(&result)) {
                await ready(self.stream.update((stream) => stream.handle()), true);
                continue;
            }
            rest = rest[result?..];
        }
        return Ok();
    }

    function drop(self: &mut WriteHalf): void {
        const _ = self.stream.update((stream) => stream.finish());
    }
}

function wouldBlock<T>(result: &Result<T, IoError>): bool {
    return match (result) {
        Err(error) => *error == IoError.WouldBlock,
        Ok(_) => false,
    };
}

struct Notice {
    waker: Waker;
    happened: Cell<bool>;
}

// Lets tasks of one executor tell each other that something happened.
export struct Signal {
    // Canceled tasks disappear from it on their own.
    private waiting: Cell<Vector<Weak<Notice>>>;

    function new(): Signal {
        return Signal { waiting: Cell.new(Vector.new()) };
    }

    // Wait for the next notification.
    function wait(self: &Signal): Future<void> {
        let notice: Rc<Notice> | null = null;
        return unsafe {
            Future.fromStep(move (context) => {
                const known = notice.take();
                if (known != null && known!.get().happened.get()) { return Some(); }
                const next = Rc.new(Notice { waker: context.waker(), happened: Cell.new(false) });
                self.waiting.update((list) => list.push(next.weak()));
                notice = next;
                return null;
            })
        };
    }

    // Continue the task that waits longest.
    function notifyOne(self: &Signal): void {
        while (true) {
            const first = self.waiting.update((list) => list.isEmpty() ? null : Some(list.removeAt(0)));
            if (first == null) { return; }
            const notice = first!.upgrade();
            if (notice == null) { continue; }
            notice!.get().happened.replace(true);
            notice!.get().waker.wake();
            return;
        }
    }

    function notifyAll(self: &Signal): void {
        for (const item of self.waiting.replace(Vector.new()).intoIterator()) {
            const notice = item.upgrade();
            if (notice == null) { continue; }
            notice!.get().happened.replace(true);
            notice!.get().waker.wake();
        }
    }
}

type Job = (move once () => void) & ThreadSafe;

struct Outcome<R> {
    result: R | null;
    waker: Waker | null;
}

// Where a thread leaves its result for a task.
struct Handover<R> {
    place: Arc<Mutex<Outcome<R>>>;

    function new(): Handover<R> {
        return Handover<R> { place: Arc.new(Mutex.new(Outcome<R> { result: null, waker: null })) };
    }

    function share(self: &Handover<R>): Handover<R> {
        return Handover<R> { place: self.place.share() };
    }

    function finish(self: &Handover<R>, result: R): void {
        let state = self.place.get().lock();
        state.getMut().result = result;
        const waker = state.getMut().waker.take();
        drop(state);
        if (waker != null) { waker!.wake(); }
    }

    // The result, or null after remembering whom to wake.
    function take(self: &Handover<R>, context: &mut FutureContext): R | null {
        let state = self.place.get().lock();
        const result = state.getMut().result.take();
        if (result == null) { state.getMut().waker = context.waker(); }
        return result;
    }
}

// Do work that waits, such as reading a file, on a thread of its own while
// other tasks run. It starts now, and still runs to its end when the future
// is dropped. For a lot of short work, `Workers` start fewer threads.
export function inThread<R>(work: (move once () => R) & ThreadSafe): Future<Result<R, IoError>> {
    const handover = Handover<R>.new();
    const own = handover.share();
    let failure = Thread.start(move () => own.finish(work())).err();
    return unsafe {
        Future.fromStep(move (context) => {
            const error = failure.take();
            if (error != null) { return Some(Err(error!)); }
            const result = handover.take(context);
            return result == null ? null : Some(Ok(result));
        })
    };
}

// Threads for work that would keep the other tasks of an executor waiting,
// such as long calculations. They end after the value was destroyed.
export struct Workers {
    private jobs: Sender<Job>;

    function start(count: usize): Result<Workers, IoError> {
        const (sender, receiver) = channel<Job>();
        const jobs = Arc.new(Mutex.new(receiver));
        for (const _ of 0..count.max(1)) {
            const own = jobs.share();
            Thread.start(move () => {
                while (true) {
                    const job = own.get().lock().get().receive();
                    if (job == null) { return; }
                    (job!)();
                }
            })?;
        }
        return Ok(Workers { jobs: sender });
    }

    // Use the same threads from another thread.
    function share(self: &Workers): Workers {
        return Workers { jobs: self.jobs.share() };
    }

    // Do work on one of the threads. It starts now, and still runs to its
    // end when the future is dropped.
    function run<R>(self: &Workers, work: (move once () => R) & ThreadSafe): Future<R> {
        const handover = Handover<R>.new();
        const own = handover.share();
        const _ = self.jobs.send(move () => own.finish(work()));
        return unsafe { Future.fromStep(move (context) => handover.take(context)) };
    }
}
