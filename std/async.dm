// Runs async functions and combines futures. One thread runs all tasks of an
// executor, and tasks give way to each other where they await something.
import { Task, Wait } from "./core/future.dm";
import { replace } from "./memory.dm";
import { Interest, poll, TcpListener, TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { Duration, sleep as pause } from "./time.dm";

extern "C" {
    function doom_rt_time(monotonic: bool): i64;
}

function now(): i64 {
    return unsafe { doom_rt_time(true) };
}

const NEVER: i64 = 9223372036854775807;

// What a task waits for.
struct Schedule {
    waits: Vector<Wait>;
    deadline: i64;
    ready: bool;

    function new(): Schedule {
        return Schedule { waits: Vector.new(), deadline: 0, ready: true };
    }

    // Tasks without a wish depend on the progress of others.
    function isIdle(self: &Schedule): bool {
        return self.waits.isEmpty() && self.deadline == NEVER;
    }

    function update(self: &mut Schedule, context: &mut FutureContext): void {
        self.waits = replace(&mut context.waits, Vector.new());
        self.deadline = context.deadline;
        self.ready = false;
    }
}

struct Running {
    task: Task;
    schedule: Schedule;
}

// Run a future to its end and return its result. Tasks from `spawn` run at
// the same time, and those that are unfinished at the end are canceled.
export function run<T>(future: Future<T>): T {
    let main = future;
    let schedule = Schedule.new();
    let tasks = Vector<Running>.new();
    while (true) {
        let progress = false;
        let started = Vector<Task>.new();
        if (schedule.ready) {
            let context = FutureContext.new();
            const result = main.poll(&mut context);
            if (result.isSome()) { return result!; }
            schedule.update(&mut context);
            started = replace(&mut context.spawned, Vector.new());
            progress = true;
        }
        let at: usize = 0;
        while (at < tasks.length) {
            if (!tasks[at].schedule.ready) {
                at += 1;
                continue;
            }
            let context = FutureContext.new();
            const finished = tasks[at].task.poll(&mut context);
            tasks[at].schedule.update(&mut context);
            for (const task of replace(&mut context.spawned, Vector.new()).intoIterator()) { started.push(task); }
            progress = true;
            if (finished) { tasks.swapRemove(at); } else { at += 1; }
        }
        for (const task of started.intoIterator()) { tasks.push(Running { task: task, schedule: Schedule.new() }); }
        wake(&mut schedule, tasks.asMutSlice(), progress);
    }
}

// Collects what an executor waits for.
struct Pause {
    items: Vector<Interest>;
    deadline: i64;
    ready: bool;

    function add(self: &mut Pause, schedule: &mut Schedule, progress: bool): void {
        if (progress && schedule.isIdle()) { schedule.ready = true; }
        if (schedule.ready) { self.ready = true; }
        self.deadline = self.deadline.min(schedule.deadline);
        for (const wait of &schedule.waits) {
            self.items.push(Interest { handle: wait.handle, read: wait.read, write: wait.write });
        }
    }

    function wait(self: &mut Pause): void {
        if (!self.ready && self.items.isEmpty() && self.deadline == NEVER) { panic("every task waits for another one"); }
        let left: i64 = 0;
        if (!self.ready) {
            // Rounding up avoids short waits that end too early.
            left = (self.deadline.saturatingSub(now()).max(0).min(3600000000000) + 999999) / 1000000;
        }
        if (!self.items.isEmpty()) {
            poll(self.items.asMutSlice(), Duration.fromMilliseconds(left)).expect("cannot wait for sockets");
        } else if (left > 0) {
            pause(Duration.fromMilliseconds(left));
        }
    }

    // Mark a task that can continue. Its sockets start at an index.
    function finish(self: &Pause, schedule: &mut Schedule, start: usize, time: i64): usize {
        if (schedule.deadline <= time) { schedule.ready = true; }
        const end = start + schedule.waits.length;
        for (const i of start..end) {
            if (self.items[i].read || self.items[i].write) { schedule.ready = true; }
        }
        return end;
    }
}

// Mark the tasks that can continue, and wait when there are none.
function wake(main: &mut Schedule, tasks: []mut Running, progress: bool): void {
    let pause = Pause { items: Vector.new(), deadline: NEVER, ready: false };
    pause.add(main, progress);
    for (const task of tasks) { pause.add(&mut task.schedule, progress); }
    pause.wait();
    const time = now();
    let at = pause.finish(main, 0, time);
    for (const task of tasks) { at = pause.finish(&mut task.schedule, at, time); }
}

// Start a task that runs next to the current one: `await spawn(work());`.
export function spawn(future: Future<void>): Future<void> {
    let task: Task | null = Some(Task.new(future));
    return unsafe {
        Future.fromStep(move (context) => {
            context.spawned.push(task.take()!);
            return Some();
        })
    };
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

// A listener whose `accept` lets other tasks run.
export struct AsyncListener {
    private inner: TcpListener;

    function bind(host: str, port: u16): Result<AsyncListener, IoError> {
        const inner = TcpListener.bind(host, port)?;
        inner.setBlocking(false)?;
        return Ok(AsyncListener { inner: inner });
    }

    function port(self: &AsyncListener): Result<u16, IoError> {
        return self.inner.port();
    }

    async function accept(self: &AsyncListener): Result<AsyncStream, IoError> {
        while (true) {
            const result = self.inner.accept();
            if (!wouldBlock(&result)) { return AsyncStream.from(result?); }
            await ready(self.inner.handle, false);
        }
    }
}

// A connection whose reads and writes let other tasks run.
export struct AsyncStream {
    private inner: TcpStream;

    function from(stream: TcpStream): Result<AsyncStream, IoError> {
        let inner = stream;
        inner.setBlocking(false)?;
        return Ok(AsyncStream { inner: inner });
    }

    // Resolving the name and connecting blocks the thread.
    function connect(host: str, port: u16): Result<AsyncStream, IoError> {
        return AsyncStream.from(TcpStream.connect(host, port)?);
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    async function read(self: &mut AsyncStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        while (true) {
            const result = self.inner.read(limit, out);
            if (!wouldBlock(&result)) { return result; }
            await ready(self.inner.handle, false);
        }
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
}

function wouldBlock<T>(result: &Result<T, IoError>): bool {
    return match (result) {
        Err(error) => *error == IoError.WouldBlock,
        Ok(_) => false,
    };
}
