// Lines, channels, and steady ticks between tasks.
import { AsyncBufferedReader, AsyncListener, AsyncReader, AsyncStream, every, sleep, spawn, timeout } from "std/async";
import { Cell, Rc } from "std/box";
import { drop } from "std/memory";
import { IoError } from "std/os";
import { IoError, System, system } from "std/os";
import { boundedChannel, channel, Receiver } from "std/sync";
import { Thread } from "std/thread";
import { Duration, Instant } from "std/time";

function ms(count: i64): Duration { return Duration.fromMilliseconds(count); }

// Gives a text in pieces, each after a while.
struct Pieces implements AsyncReader {
    text: str;
    size: usize;
    fails: bool = false;

    async function read(self: &mut Pieces, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        await sleep(ms(0));
        if (self.fails && self.text.isEmpty()) { return Err(IoError.ConnectionReset); }
        const count = self.size.min(self.text.length).min(limit);
        out.append(self.text[..count].bytes());
        self.text = self.text[count..];
        return Ok(count);
    }
}

test "lines in pieces of all sizes" {
    for (const size of [1 as usize, 2, 3, 7, 100]) {
        let lines = Vector<String>.new();
        for await (const line of AsyncBufferedReader.new(Pieces { text: "one\r\n\ntwo\nthree", size: *size })) {
            lines.push(line.expect("a line"));
        }
        assert(lines.join("|") == "one||two|three");
    }
}

test "lines and bytes from one source" {
    let reader = AsyncBufferedReader.new(Pieces { text: "4\nabcdrest", size: 3 });
    assert((await reader.readLine()) == Ok(`4`));
    assert((await reader.readExactly(4)) == Ok(Some("abcd".bytes().toVector())));
    assert((await reader.readExactly(5)).err() == IoError.InvalidData);
    let rest = Vector<u8>.new();
    while ((await reader.read(10, &mut rest)).expect("bytes") > 0) {}
    assert(rest == "rest".bytes().toVector());
}

test "errors end a loop over lines" {
    let results = Vector<Result<String, IoError>>.new();
    for await (const line of AsyncBufferedReader.new(Pieces { text: "a\nb", size: 9, fails: true })) { results.push(line); }
    assert(results.length == 2 && results.pop()!.err() == IoError.ConnectionReset);
    let count = 0;
    for await (const line of AsyncBufferedReader.withLimit(Pieces { text: "ab\nlonger\nc", size: 2 }, 3)) {
        count += 1;
        assert(line.isOk() == (count == 1));
    }
    assert(count == 2);
}

test "a canceled read loses nothing" {
    let reader = AsyncBufferedReader.new(Pieces { text: "slow line\n", size: 1 });
    while ((await timeout(reader.readLine(), ms(0))) is None) {}
    assert((await reader.readLine()) == Ok(null));
}

test "one task reads and another writes" {
    if (system() == System.Wasi) { return; }
    let listener = AsyncListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    await spawn(async move {
        for await (const stream of listener) {
            let (reader, writer) = stream.expect("accept").split();
            const (sender, replies) = channel<String>();
            await spawn(async move {
                for await (const reply of replies) { (await writer.writeText(`${reply}\n`)).expect("write"); }
            });
            for await (const line of AsyncBufferedReader.new(reader)) { assert(sender.send(`got ${line.expect("read")}`).isOk()); }
        }
    });
    let (reader, writer) = AsyncStream.connect("127.0.0.1", port).expect("connect").split();
    (await writer.writeText("one\ntwo\n")).expect("write");
    // The server sees the end, answers, and then closes its side too.
    drop(writer);
    let answers = Vector<String>.new();
    for await (const line of AsyncBufferedReader.new(reader)) { answers.push(line.expect("read")); }
    assert(answers.join(",") == "got one,got two");
}

test "a large answer waits for space while the other half reads" {
    if (system() == System.Wasi) { return; }
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    const size: usize = 4000000;
    await spawn(async move {
        let (reader, writer) = (await listener.accept()).expect("accept").split();
        // Send back everything that arrives.
        let buffer = Vector<u8>.new();
        while ((await reader.read(65536, &mut buffer)).expect("read") > 0) {
            (await writer.write(&buffer)).expect("write");
            buffer.clear();
        }
    });
    let (reader, writer) = AsyncStream.connect("127.0.0.1", port).expect("connect").split();
    await spawn(async move { (await writer.write(&Vector.filled(7 as u8, size))).expect("write"); });
    let back = Vector<u8>.new();
    while ((await reader.read(65536, &mut back)).expect("read") > 0) {}
    assert(back.length == size);
}

async function total(receiver: Receiver<i32>): i32 {
    let sum = 0;
    for await (const value of receiver) { sum += value; }
    return sum;
}

test "channels between tasks and threads" {
    if (system() == System.Wasi) { return; }
    const (sender, receiver) = boundedChannel<i32>(2);
    const other = sender.share();
    await spawn(async move { for (const i of 0..50) { assert((await sender.sendAsync(i)).isOk()); } });
    let thread = Thread.start(move () => { for (const i of 0..50) { assert(other.send(i).isOk()); } }).expect("thread");
    assert(await total(receiver) == 2 * 49 * 50 / 2);
    thread.join();
}

test "a channel without its other side" {
    const (sender, receiver) = boundedChannel<i32>(1);
    assert(await sender.sendAsync(1) == Ok());
    const waiting = await spawn(async move { await sender.sendAsync(2) });
    await sleep(ms(1));
    drop(receiver);
    assert(await waiting.join() == Err(2));
    const (second, nobody) = channel<String>();
    drop(second);
    assert(await nobody.receiveAsync() == null);
}

test "a receiver that gave up does not take values" {
    const (sender, receiver) = channel<i32>();
    assert(await timeout(receiver.receiveAsync(), ms(1)) is None);
    assert(sender.send(5).isOk());
    assert(await receiver.receiveAsync() == 5);
}

test "ticks keep their pace" {
    const start = Instant.now();
    let count = 0;
    for await (const _ of every(ms(10))) {
        count += 1;
        // Slow work does not add up.
        await sleep(ms(6));
        if (count == 5) { break; }
    }
    const spent = start.elapsed().milliseconds();
    assert(spent >= 55);
    const shared = Rc.new(Cell.new(0));
    shared.update((value) => { *value += 1; });
    assert(shared.get().get() == 1);
}
