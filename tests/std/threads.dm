import { System, system } from "std/os";
import { Arc, Atomic, Mutex, Receiver, Sender, boundedChannel, channel } from "std/sync";
import { Thread, parallelFor, parallelMap, processorCount } from "std/thread";

test "threads return results" {
    if (system() == System.Wasi) { return; }
    const text = String.from("abc");
    let thread = Thread.start(move () => text.toUpperAscii()).expect("start");
    assert(thread.join() == "ABC", "result");
    let quiet = Thread.start(move () => {}).expect("start");
    quiet.join();
    const _detached = Thread.start(move () => 1).expect("start");
}

test "mutex and atomics" {
    if (system() == System.Wasi) { return; }
    const total = Arc.new(Mutex.new(0));
    const calls = Arc.new(Atomic.new<u64>(0));
    let threads = Vector<Thread<void>>.new();
    for (const _ of 0..8) {
        const (total, calls) = (total.share(), calls.share());
        threads.push(Thread.start(move () => {
            for (const _ of 0..1000) {
                total.get().with((value) => { *value += 1; });
                calls.get().add(1);
            }
        }).expect("start"));
    }
    for (const thread of &mut threads) { thread.join(); }
    assert(*total.get().lock().get() == 8000 && calls.get().load() == 8000, "no lost updates");
    assert(calls.get().compareSwap(8000, 5) == 8000 && calls.get().swap(1) == 5, "exchange");
}

test "channels" {
    if (system() == System.Wasi) { return; }
    const (sender, receiver) = channel<String>();
    let threads = Vector<Thread<void>>.new();
    for (const id of 0..4) {
        const own = sender.share();
        threads.push(Thread.start(move () => {
            for (const n of 0..100) { own.send(`${id * 100 + n}`).expect("receiver is open"); }
        }).expect("start"));
    }
    sender.send(String.from("1000")).expect("receiver is open");
    const finish = (_: Sender<String>) => {};
    finish(sender);
    let sum: i64 = 0;
    let input = receiver;
    for (const text of &mut input) { sum += text.parseI64()!; }
    assert(sum == 399 * 200 + 1000, `${sum}`);
}

test "bounded channels wait for the receiver" {
    if (system() == System.Wasi) { return; }
    const (sender, receiver) = boundedChannel<i32>(2);
    let producer = Thread.start(move () => {
        for (const i of 0..50) { sender.send(i).expect("receiver is open"); }
    }).expect("start");
    for (const i of 0..50) { assert(receiver.receive()! == i, "order"); }
    assert(receiver.receive() == null && receiver.tryReceive() == null, "closed");
    producer.join();
    const (lonely, gone) = channel<i32>();
    const close = (_: Receiver<i32>) => {};
    close(gone);
    assert(lonely.send(1).isErr(), "no receiver");
}

test "parallel loops" {
    const counts = [Atomic.new<u32>(0), Atomic.new<u32>(0)];
    parallelFor(1000, (i) => { counts[i % 2].add(i as u32); });
    assert(counts[0].load() == 249500 && counts[1].load() == 250000, "every index once");
    const items = Vector.from([1, 2, 3, 4, 5]);
    assert(parallelMap(&items, (x) => `<${*x * 2}>`).join("") == "<2><4><6><8><10>", "order");
    parallelFor(0, (_) => panic("no work"));
    assert(processorCount() > 0, "processors");
}
