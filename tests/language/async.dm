// Async functions, await, and the destruction of unfinished work.
import { Cell, Rc } from "std/box";
import { run, sleep, yieldNow } from "std/async";
import { Duration } from "std/time";

struct Noisy {
    name: String;
    log: Rc<Cell<String>>;

    function drop(self: &mut Noisy): void {
        self.log.get().update((log) => log.push(&self.name));
    }
}

function noisy(name: str, log: &Rc<Cell<String>>): Noisy {
    return Noisy { name: String.from(name), log: log.share() };
}

async function add(left: i32, right: i32): i32 {
    await yieldNow();
    return left + right;
}

async function sum(count: i32): i32 {
    let total = 0;
    for (const i of 0..count) {
        if (i == 3) { continue; }
        if (i == 6) { break; }
        total = await add(total, i);
    }
    return total;
}

test "results and control flow" {
    assert(run(sum(10)) == 12);
    assert(run(sum(0)) == 0);
}

async function factorial(n: u64): u64 {
    if (n <= 1) { return 1; }
    const rest = await factorial(n - 1);
    return n * rest;
}

test "recursion" {
    assert(run(factorial(10)) == 3628800);
}

async function longest(left: &str, right: &str): str {
    await yieldNow();
    return left.length >= right.length ? *left : *right;
}

async function change(items: &mut Vector<i32>): void {
    for (const item of items.asMutSlice()) {
        await yieldNow();
        *item *= 2;
    }
    items.push(0);
}

test "borrowed arguments" {
    const name = String.from("borrowed");
    const text = name.asStr();
    const other = "no";
    assert(run(longest(&text, &other)) == "borrowed");
    let items = Vector.from([1, 2, 3]);
    run(change(&mut items));
    assert(items == Vector.from([2, 4, 6, 0]));
}

async function checked(value: i32): Result<i32, String> {
    await yieldNow();
    if (value < 0) { return Err(String.from("negative")); }
    return Ok(value);
}

async function total(values: Vector<i32>): Result<i32, String> {
    let sum = 0;
    for (const value of &values) {
        const next = await checked(*value);
        sum += next?;
    }
    return Ok(sum);
}

test "errors propagate" {
    assert(run(total(Vector.from([1, 2, 3]))).expect("total") == 6);
    assert(run(total(Vector.from([1, -2, 3]))).isErr());
}

async function steps(log: Rc<Cell<String>>): void {
    const _a = noisy("a", &log);
    {
        const _b = noisy("b", &log);
        await yieldNow();
    }
    const c = noisy("c", &log);
    drop(c);
    await yieldNow();
    const _d = noisy("d", &log);
}

test "unfinished work is destroyed once" {
    const expected = ["", "ba", "bca", "bcda"];
    for (const polls of 0..4) {
        const log = Rc.new(Cell.new(String.new()));
        let future = steps(log.share());
        let finished = false;
        for (const _ of 0..polls) {
            let context = FutureContext.new();
            finished = future.poll(&mut context).isSome();
        }
        assert(finished == (polls == 3));
        drop(future);
        assert(log.get().replace(String.new()) == expected[polls]);
        assert(log.owners() == 1);
    }
}

struct Counter {
    count: i32;

    async function increase(self: &mut Counter, by: i32): i32 {
        await sleep(Duration.fromMicroseconds(10));
        self.count += by;
        return self.count;
    }
}

async function twice<T extends Clone>(value: T): (T, T) {
    await yieldNow();
    return (value.clone(), value);
}

test "methods and generic functions" {
    let counter = Counter { count: 1 };
    assert(run(counter.increase(4)) == 5);
    assert(counter.count == 5);
    const (left, right) = run(twice(String.from("x")));
    assert(left == right);
}

async function deferred(log: &Cell<String>): void {
    defer log.update((text) => text.push("defer "));
    await yieldNow();
    log.update((text) => text.push("body "));
}

test "defer runs at the end" {
    const log = Cell.new(String.new());
    run(deferred(&log));
    assert(log.replace(String.new()) == "body defer ");
}

// The state of a function has a name of its own in C.
async function named(state: i32, s1: i32): i32 {
    await yieldNow();
    return state * s1;
}

test "parameters with any name" { assert(run(named(6, 7)) == 42); }

struct Line { count: i32; }

extend Line {
    async function next(self: &mut Line): i32 | null {
        await yieldNow();
        self.count += 1;
        return self.count < 4 ? Some(self.count) : null;
    }
}

async function readAll(): i32 {
    let line = Line { count: 0 };
    let sum = 0;
    // The finished call no longer borrows `line`.
    while (await line.next() is Some(value)) { sum += value * line.count; }
    return sum + line.count;
}

test "a finished future releases what it borrows" {
    assert(run(readAll()) == 1 + 4 + 9 + 4);
}

async function number(text: str): Result<i32, String> {
    await yieldNow();
    return Ok(text.parseI32() ?? return Err(`no number: ${text}`));
}

async function added(left: str, right: str): Result<i32, String> {
    const first = await number(left)?;
    return Ok(first + await number(right)? + (await number("1"))?);
}

function chosen(isFine: bool): Result<Future<i32>, String> {
    return isFine ? Ok(readAll()) : Err("none".toString());
}

async function inside(isFine: bool): Result<i32, String> { return Ok(await chosen(isFine)?); }

test "a question mark after await applies to the value" {
    assert(run(added("2", "3")).ok() == 6);
    assert(run(added("2", "x")).err() == "no number: x");
    assert(run(inside(true)).ok() == 18 && run(inside(false)).isErr());
}

test "a test can await" {
    assert(await readAll() == 18);
    let values = Vector.new();
    for (const text of ["4", "5"]) { values.push((await number(text)).ok()!); }
    assert(values == [4, 5]);
}

async function checkLater(value: i32): Result<void, String> {
    await yieldNow();
    if (value == 0) { return; }
    if (value < 0) { return Err("negative".toString()); }
}

test "an async function that only reports failures needs no Ok at its end" {
    assert((await checkLater(0)).isOk() && (await checkLater(1)).isOk() && (await checkLater(-1)).isErr());
}
