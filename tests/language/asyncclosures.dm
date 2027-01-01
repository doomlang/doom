// Closures and blocks that can wait.
import { allDone, sleep, spawn, yieldNow } from "std/async";
import { Cell, Rc } from "std/box";
import { Duration } from "std/time";

async function twice(value: i32): i32 {
    await yieldNow();
    return value * 2;
}

async function apply<T>(value: i32, change: (i32) => Future<T>): T { return await change(value); }

test "a block is a future" {
    const number = 4;
    const future = async {
        const first = await twice(number);
        return first + 1;
    };
    assert(await future == 9);
    let steps = 0;
    await async { for (const i of 0..3) { steps += await twice(i); } };
    assert(steps == 6);
}

test "closures wait" {
    const double = async (value: i32) => await twice(value) + 1;
    assert(await double(3) == 7);
    const typed = async (value: i32): u64 => { await yieldNow(); return value as u64; };
    assert(await typed(5) == 5);
    assert(await apply(4, async (value) => await twice(value)) == 8);
    assert(await apply(4, async (value) => `${await twice(value)}`) == "8");
    const none = async () => { await yieldNow(); };
    await none();
}

test "futures own their parameters and borrow the rest" {
    const names = Vector.of([`a`, `b`]);
    const greet = async (name: String, at: usize) => {
        await yieldNow();
        return `${name} ${names[at]}`;
    };
    assert(await greet(`hi`, 1) == "hi b" && await greet(`oh`, 0) == "oh a");
    assert(names.length == 2);
}

test "errors leave only the closure" {
    const parse = async (text: str): Result<i32, String> => {
        await yieldNow();
        return Ok(text.parseI32() ?? return Err(`no number`));
    };
    assert((await parse("5")).ok() == Some(5) && (await parse("x")).isErr());
    const check = async (text: str): Result<void, String> => { await parse(text)?; };
    assert((await check("5")).isOk() && (await check("x")).isErr());
}

test "moved values belong to the future" {
    const text = `text`;
    const task = await spawn(async move { await yieldNow(); return text.length; });
    assert(await task.join() == 4);
}

test "every call shares what the closure owns" {
    const total = Rc.new(Cell.new(0));
    const shared = total.share();
    const factor = 3;
    const add = async move (value: i32) => {
        await sleep(Duration.fromMilliseconds(1));
        shared.get().set(shared.get().get() + value * factor);
    };
    await allDone(Vector.of([add(1), add(2)]));
    await add(3);
    assert(total.get().get() == 18);
}

test "blocks in blocks" {
    let found = 0;
    await async {
        const inner = async (value: i32) => { await yieldNow(); return value + 1; };
        found += await inner(2);
        found += await async { await yieldNow(); return found * 2; };
    };
    assert(found == 9);
}

function async(value: i32): i32 { return value; }

test "async can still be a name" {
    assert(async(3) == 3 && [1].iterate().map((at) => async(*at)).sum() == 1);
}
