// Threads. Functions that run on another thread own what they capture, and
// everything they use must be ThreadSafe.
import { dropInPlace, pointerAdd, pointerRead, pointerWrite } from "./core/intrinsics.dm";
import { allocate, release } from "./memory.dm";
import { IoError, checkStatus } from "./os.dm";
import { Arc, Atomic, Mutex } from "./sync.dm";

extern "C" {
    function doom_rt_thread_start(entry: extern "C" (*mut void) => void, data: *mut void, out: *mut *mut void): i64;
    function doom_rt_thread_join(thread: *mut void): void;
    function doom_rt_thread_detach(thread: *mut void): void;
    function doom_rt_cpu_count(): i64;
    function doom_rt_yield(): void;
}

type Task = (move once () => void) & ThreadSafe;

extern "C" function runTask(data: *mut void): void {
    const place = data as *mut Task;
    const task = unsafe { pointerRead(place) };
    unsafe { release(place, 1); }
    task();
}

// A running thread. Without a call to `join` it finishes on its own, and it
// stops when the program ends.
export struct Thread<R> {
    private handle: *mut void;
    private result: Arc<Mutex<R | null>>;

    // Fails when the system has no threads or cannot start another one.
    function start(run: (move once () => R) & ThreadSafe): Result<Thread<R>, IoError> {
        const result = Arc.new(Mutex.new<R | null>(null));
        const slot = result.share();
        const task: Task = move () => {
            const value = run();
            slot.get().lock().set(Some(value));
        };
        const place = allocate<Task>(1);
        let handle = 0 as *mut void;
        const status = unsafe {
            pointerWrite(place, task);
            doom_rt_thread_start(runTask, place as *mut void, &mut handle)
        };
        if (status < 0) {
            unsafe {
                dropInPlace(place);
                release(place, 1);
            }
        }
        checkStatus(status)?;
        return Ok(Thread<R> { handle: handle, result: result });
    }

    // Wait for the thread and return its result.
    function join(self: &mut Thread<R>): R {
        if (self.handle as usize == 0) { panic("the thread was already joined"); }
        unsafe { doom_rt_thread_join(self.handle); }
        self.handle = 0 as *mut void;
        return self.result.get().lock().getMut().take().expect("the thread has no result");
    }

    function drop(self: &mut Thread<R>): void {
        if (self.handle as usize != 0) { unsafe { doom_rt_thread_detach(self.handle); } }
    }
}

// Number of threads that can run at the same time.
export function processorCount(): usize {
    return unsafe { doom_rt_cpu_count() } as usize;
}

// Let other threads run.
export function yieldNow(): void {
    unsafe { doom_rt_yield(); }
}

// Call a function for every index below a count, spread over the processors.
// Returns when all calls are done.
export function parallelFor(count: usize, run: ((usize) => void) & ThreadSafe): void {
    const next = Atomic.new<usize>(0);
    const work = (): void => {
        while (true) {
            const index = next.add(1);
            if (index >= count) { return; }
            run(index);
        }
    };
    // Every thread is joined below, so borrowing `work` is safe.
    const address = &work as *const (() => void) as usize;
    let threads = Vector<Thread<void>>.new();
    for (const _ of 1..processorCount().min(count).max(1)) {
        const thread = Thread.start(move () => { unsafe { (*(address as *const (() => void)))(); } });
        // The current thread does the work that no other thread can.
        match (thread) {
            Ok(started) => { threads.push(started); },
            Err(_) => { break; },
        }
    }
    work();
    for (const thread of &mut threads) { thread.join(); }
}

// Transform the elements of a slice in parallel, keeping their order.
export function parallelMap<T extends ThreadSafe, U extends ThreadSafe>(items: []T, change: ((&T) => U) & ThreadSafe): Vector<U> {
    const data = allocate<U>(items.length);
    const address = data as usize;
    parallelFor(items.length, (index) => {
        unsafe { pointerWrite(pointerAdd(address as *mut U, index), change(&items[index])); }
    });
    return unsafe { Vector<U>.fromRaw(data, items.length) };
}
