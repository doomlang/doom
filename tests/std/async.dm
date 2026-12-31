import { all, AsyncListener, AsyncStream, both, inThread, race, run, Signal, sleep, spawn, timeout, Workers, yieldNow } from "std/async";
import { Cell, Rc } from "std/box";
import { drop } from "std/memory";
import { exists, removeFile } from "std/fs";
import { TcpListener, TcpStream, UdpSocket } from "std/net";
import { IoError, System, system } from "std/os";
import { Duration, Instant, sleep as pause, unixNanoseconds } from "std/time";

function ms(count: i64): Duration { return Duration.fromMilliseconds(count); }

async function after<T>(delay: i64, value: T): T {
    await sleep(ms(delay));
    return value;
}

test "futures run at the same time" {
    const start = Instant.now();
    const (left, right) = run(both(after(40, 1), after(40, "two")));
    assert(left == 1 && right == "two");
    let items = Vector<Future<i32>>.new();
    for (const i of 0..5) { items.push(after((30 - i * 5) as i64, i)); }
    assert(run(all(items)) == Vector.from([0, 1, 2, 3, 4]));
    assert(start.elapsed().milliseconds() >= 70);
}

test "race and timeout" {
    let items = Vector<Future<i32>>.new();
    items.push(after(5000, 1));
    items.push(after(5, 2));
    assert(run(race(items)) == 2);
    assert(run(timeout(after(5000, 1), ms(5))) == null);
    assert(run(timeout(after(1, 7), ms(5000))) == 7);
}

async function work(id: i32, log: Rc<Cell<Vector<i32>>>): void {
    for (const _ of 0..3) {
        log.get().update((items) => items.push(id));
        await yieldNow();
    }
}

async function workers(log: Rc<Cell<Vector<i32>>>): void {
    await spawn(work(1, log.share()));
    await spawn(work(2, log.share()));
    while (log.owners() > 2) { await sleep(ms(1)); }
}

test "spawned tasks take turns" {
    const log = Rc.new(Cell.new(Vector<i32>.new()));
    run(workers(log.share()));
    const items = log.get().replace(Vector.new());
    assert(items == Vector.from([1, 2, 1, 2, 1, 2]));
}

async function echo(stream: AsyncStream): void {
    let own = stream;
    let bytes = Vector<u8>.new();
    while (true) {
        bytes.clear();
        const count = await own.read(4096, &mut bytes);
        if (count.expect("io") == 0) { break; }
        const sent = await own.write(&bytes);
        sent.expect("write");
    }
}

async function serve(listener: AsyncListener): void {
    while (true) {
        const stream = await listener.accept();
        await spawn(echo(stream.expect("io")));
    }
}

async function client(port: u16, id: u8, size: usize): Result<usize, IoError> {
    let stream = AsyncStream.connect("127.0.0.1", port)?;
    let data = Vector<u8>.new();
    data.resize(size, id);
    let received = Vector<u8>.new();
    let sent: usize = 0;
    while (sent < size) {
        const end = (sent + 65536).min(size);
        const written = await stream.write(data[sent..end]);
        written?;
        while (received.length < end) {
            const count = await stream.read(65536, &mut received);
            if (count? == 0) { return Err(IoError.ConnectionReset); }
        }
        sent = end;
    }
    return received == data ? Ok(size) : Err(IoError.InvalidData);
}

async function network(): void {
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("io");
    const port = listener.port().expect("io");
    await spawn(serve(listener));
    let clients = Vector<Future<Result<usize, IoError>>>.new();
    for (const i of 0..8) { clients.push(client(port, i as u8, 200000)); }
    for (const result of (await all(clients)).intoIterator()) { assert(result.expect("io") == 200000); }
}

test "a server and its clients share a thread" {
    if (system() == System.Wasi) { return; }
    run(network());
}

test "datagrams" {
    if (system() == System.Wasi) { return; }
    const (left, right) = (UdpSocket.bind("127.0.0.1", 0).expect("io"), UdpSocket.bind("127.0.0.1", 0).expect("io"));
    const to = left.resolve("127.0.0.1", right.port().expect("io")).expect("io");
    left.send("ping".bytes(), &to).expect("io");
    const packet = right.receive().expect("io");
    assert(packet.bytes.asSlice() == "ping".bytes());
    right.send("pong".bytes(), &packet.from).expect("io");
    const answer = left.receive().expect("io");
    assert(answer.bytes.asSlice() == "pong".bytes() && answer.from.equals(&to));
    right.setTimeout(ms(5)).expect("io");
    assert(right.receive().isErr());
}

async function turns(signal: Rc<Signal>, count: Rc<Cell<i32>>): void {
    await signal.get().wait();
    count.get().update((value) => { *value += 1; });
}

async function signals(): i32 {
    const (signal, count) = (Rc.new(Signal.new()), Rc.new(Cell.new(0)));
    // A task that gave up takes no notification.
    assert((await timeout(turns(signal.share(), count.share()), ms(1))) == null);
    for (const _ of 0..5) { await spawn(turns(signal.share(), count.share())); }
    await sleep(ms(1));
    signal.get().notifyOne();
    while (count.get().get() == 0) { await yieldNow(); }
    await sleep(ms(1));
    assert(count.get().get() == 1);
    signal.get().notifyAll();
    while (count.owners() > 1) { await yieldNow(); }
    return count.get().get();
}

test "signals between tasks" {
    assert(run(signals()) == 5);
}

async function calculate(): i32 {
    const workers = Workers.start(3).expect("threads");
    let results = Vector<Future<i32>>.new();
    for (const i of 0..20) {
        results.push(workers.run(move () => {
            pause(ms(2));
            return i * i;
        }));
    }
    const text = await workers.run(() => String.from("owned"));
    assert(text == "owned");
    let sum: i32 = 0;
    for (const value of await all(results)) { sum += value; }
    return sum;
}

async function later(value: i32, log: Rc<Cell<i32>>): String {
    await sleep(ms(2));
    log.update((count) => { *count += value; });
    return value.toString();
}

async function handles(): i32 {
    const log = Rc.new(Cell.new(0));
    const first = await spawn(later(1, log.share()));
    const second = await spawn(later(10, log.share()));
    const third = await spawn(later(100, log.share()));
    assert(!first.isFinished());
    second.cancel();
    assert(second.isFinished() && log.owners() == 3);
    assert(await first.join() == "1");
    while (!third.isFinished()) { await yieldNow(); }
    third.cancel();
    assert(await third.join() == "100");
    // An endless task ends with `cancel`, also when it would never wake.
    const signal = Rc.new(Signal.new());
    const endless = await spawn(turns(signal.share(), log.share()));
    await yieldNow();
    endless.cancel();
    assert(signal.owners() == 1);
    // The handle is not needed.
    await spawn(later(1000, log.share()));
    await sleep(ms(5));
    return log.get().get();
}

test "results of tasks, and canceling them" {
    assert(run(handles()) == 1101);
}

test "work on other threads" {
    if (system() == System.Wasi) { return; }
    assert(run(calculate()) == 2470);
}

test "many timers" {
    let items = Vector<Future<i32>>.new();
    for (const i of 0..2000) { items.push(after((i % 7) as i64, i)); }
    assert(run(all(items)).length == 2000);
}

// Give a stream more than the network takes, and wait until it moves again.
async function fillAndWait(stream: AsyncStream, writeFirst: bool): bool {
    let own = stream;
    const text = "x".repeat(65536);
    // The system moves some of it on, and then there is place again.
    for (const _ of 0..10) {
        while (own.tryWrite(text.bytes()).isOk()) {}
        await sleep(Duration.fromMilliseconds(10));
    }
    let either = Vector<Future<void>>.new();
    either.push(own.ready(writeFirst));
    either.push(own.ready(!writeFirst));
    return (await timeout(race(either), Duration.fromSeconds(2))) != null;
}

// Only read or only write, and keep the connection open: its end would wake
// the other side, too.
async function answerLater(listener: AsyncListener, reads: bool): void {
    let stream = (await listener.accept()).expect("accept");
    await sleep(Duration.fromMilliseconds(300));
    if (reads) {
        let all = Vector<u8>.new();
        while ((await timeout(stream.read(65536, &mut all), Duration.fromMilliseconds(100))) != null) {}
    } else { (await stream.write("x".bytes())).expect("write"); }
    await sleep(Duration.fromSeconds(5));
}

// The other side is a task of its own, so that only the socket wakes this one.
async function alongside(work: Future<void>, main: Future<bool>): bool {
    await spawn(work);
    return await main;
}

test "waiting for both directions of a socket" {
    if (system() == System.Wasi) { return; }
    for (const reads of [true, false]) {
        const listener = AsyncListener.bind("127.0.0.1", 0).expect("bind");
        const stream = AsyncStream.connect("127.0.0.1", listener.port().expect("port")).expect("connect");
        const start = Instant.now();
        const moved = run(alongside(answerLater(listener, *reads), fillAndWait(stream, *reads)));
        assert(moved && start.elapsed() < Duration.fromSeconds(1), "the other side has to wake the task");
    }
}

async function countTicks(ticks: Rc<Cell<i32>>): void {
    while (true) {
        await sleep(ms(5));
        ticks.get().update((n) => { *n += 1; });
    }
}

async function isSeven(work: Future<Result<i32, IoError>>): bool {
    return (await work)! == 7;
}

test "work on a thread of its own" {
    if (system() == System.Wasi) { return; }
    const ticks = Rc.new(Cell.new<i32>(0));
    const work = inThread(() => {
        pause(ms(60));
        return 7;
    });
    assert(run(alongside(countTicks(ticks.share()), isSeven(work))) && ticks.get().get() > 2, "other tasks run meanwhile");
}

test "connecting without blocking" {
    if (system() == System.Wasi) { return; }
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    const stream = run(AsyncStream.connectWithin("127.0.0.1", port, Duration.fromSeconds(5)));
    assert(stream.isOk());
    const missing = run(AsyncStream.connectWithin("name.invalid", port, Duration.fromSeconds(20)));
    assert(missing.isErr());
}

async function echoOnce(listener: AsyncListener): void {
    let stream = (await listener.accept()).expect("accept");
    let bytes = Vector<u8>.new();
    (await stream.read(100, &mut bytes)).expect("read");
    (await stream.write(&bytes)).expect("write");
}

test "sockets with a path" {
    if (system() == System.Wasi) { return; }
    const path = `doom-${unixNanoseconds()}.sock`;
    assert(TcpStream.connectLocal(&path).isErr() && TcpListener.bindLocal("x".repeat(200)).isErr());
    const first = TcpListener.bindLocal(&path).expect("bind");
    assert(first.port().isErr());
    // Somebody listens there.
    assert(TcpListener.bindLocal(&path).isErr());
    drop(first);
    if (system() == System.Windows) { removeFile(&path).expect("remove"); }
    const listener = AsyncListener.from(TcpListener.bindLocal(&path).expect("bind again")).expect("listener");
    let stream = AsyncStream.from(TcpStream.connectLocal(&path).expect("connect")).expect("stream");
    let bytes = Vector<u8>.new();
    assert(run(alongside(echoOnce(listener), greetOver(&mut stream, &mut bytes))) && bytes.asSlice() == "hello".bytes());
    assert(exists(&path));
    removeFile(&path).expect("remove");
}

async function greetOver(stream: &mut AsyncStream, out: &mut Vector<u8>): bool {
    (await stream.write("hello".bytes())).expect("write");
    return (await stream.read(100, out)).expect("read") == 5;
}
