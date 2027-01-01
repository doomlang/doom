// Arithmetic, control flow, and bindings.
import { maxValue, minValue, wrappingAdd, wrappingMul } from "std/core/intrinsics";

function factorial(n: u64): u64 {
    return n < 2 ? 1 : n * factorial(n - 1);
}

test "integer arithmetic" {
    assert(7 / 2 == 3 && -7 / 2 == -3 && -7 % 3 == -1, "division truncates");
    assert(factorial(20) == 2432902008176640000, "factorial");
    assert(1 + 2 * 3 - 4 == 3, "precedence");
    assert((0xF0 | 0x0F) == 0xFF && (0xFF & 0x18) == 0x18 && (5 ^ 1) == 4, "bitwise");
    assert(1 as u8 << 7 == 128 && 128 as u8 >> 7 == 1, "shifts");
    assert(2 as u8 << 7 == 0 && (1 as i32) << 31 == minValue<i32>(), "shifts drop bits");
    assert(-8 >> 1 == -4 && ~0 == -1, "signed shift");
    assert(maxValue<i64>() == 9223372036854775807 && minValue<i64>() == -9223372036854775808, "limits");
    assert(wrappingAdd<u8>(250, 10) == 4 && wrappingMul<u8>(16, 17) == 16, "wrapping");
}

test "checked arithmetic" {
    const big: u8 = 200;
    assert(big.checkedAdd(100) == null, "overflow is null");
    assert(big.checkedAdd(55)! == 255, "fits");
    assert(big.checkedSub(201) == null, "underflow is null");
}

test "casts" {
    assert(-1 as i32 as i64 == -1, "sign extension");
    assert(3.99 as i32 == 3 && -3.99 as i32 == -3, "float to integer truncates");
    assert(true as i32 == 1 && 'a' as u32 == 97, "small types");
    assert(truncate<u8, i32>(-1) == 255, "truncate");
    let limit: usize = 5;
    assert(3 as usize < limit, "a cast before a comparison");
}

test "loops" {
    let sum = 0;
    for (const i of 0..10) {
        if (i == 3) { continue; }
        if (i == 6) { break; }
        sum += i;
    }
    assert(sum == 0 + 1 + 2 + 4 + 5, "break and continue");
    for (let i = 0; i < 4; i++) { sum -= i; }
    assert(sum == 6, "counted loop");
    let steps = 0;
    while (sum > 0) {
        sum -= 2;
        steps++;
    }
    assert(steps == 3, "while loop");
    let last: u8 = 0;
    for (const b of 250 as u8..=255) { last = b; }
    assert(last == 255, "inclusive ranges reach the maximum");
}

test "short circuit evaluation" {
    let calls = 0;
    const count = (): bool => {
        calls += 1;
        return true;
    };
    assert(!(false && count()) && (true || count()), "result");
    assert(calls == 0, "the right side was skipped");
}

test "floating point" {
    const half = 0.5;
    assert(half + half == 1.0 && 7.5 % 2.0 == 1.5, "arithmetic");
    const small: f32 = 0.1;
    assert(small as f64 != 0.1, "single precision");
}

test "tuples and arrays" {
    const pair = (1, "two");
    const (number, text) = pair;
    assert(number == 1 && text == "two" && pair.0 == 1, "tuple");
    let grid: [[i32; 3]; 2] = [[0; 3]; 2];
    grid[1][2] = 7;
    assert(grid[1][2] == 7 && grid[0][2] == 0 && grid.length == 2, "nested arrays");
    const numbers = [1, 2, 3, 4];
    const middle = numbers[1..3];
    assert(middle.length == 2 && middle[0] == 2, "slice");
    assert(numbers[..=1].length == 2 && numbers[2..].length == 2, "open ranges");
}

test "any integer type can index" {
    const numbers = Vector.from([10, 20, 30]);
    let sum = 0;
    for (const i of 0..3) { sum += numbers[i] + [1, 2, 3][i]; }
    const at: u8 = 1;
    assert(sum == 66 && numbers[at..][0] == 20 && "abc"[at] == 'b', "indexing");
}

test "value blocks" {
    const x = 3;
    const kind = match (x) {
        0 => "zero",
        n if (n % 2 == 0) => "even",
        _ => {
            if (x > 100) { "large" } else { "odd" }
        },
    };
    assert(kind == "odd", "match value");
}

test "defer runs in reverse order" {
    let order = String.new();
    {
        defer order.push("c");
        defer {
            order.push("b");
        }
        order.push("a");
    }
    assert(order == "abc", order.asStr());
}

test "chained fallbacks" {
    const (a, b): (i32 | null, i32 | null) = (null, 2);
    assert((a ?? b ?? 3) == 2, "second value");
    assert((a ?? a ?? 3) == 3, "last value");
}

test "comparing optional values" {
    const (a, b): (i32 | null, i32 | null) = (null, 2);
    assert(a != b && b == 2 && a == null, "numbers");
    const name: String | null = String.from("x");
    assert(name == Some(String.from("x")) && name == "x" && name != "y", "strings");
    const two = 2;
    assert(b == two && two == b && a != two, "plain values");
}

test "iterating over collections" {
    let map = Map<String, i32>.new();
    map.set(String.from("a"), 1);
    map.set(String.from("b"), 2);
    let text = String.new();
    for (const (key, value) of &map) { text.push(`${key}${value}`); }
    for (const (key, _) of map) { text.push(key); }
    assert(text == "a1b2ab", &text);
}

test "labeled loops" {
    let seen = String.new();
    outer: for (const i of 0..4) {
        let j = 0;
        while (true) {
            if (j == i) { continue outer; }
            if (i == 3) { break outer; }
            seen.push(`${i}${j} `);
            j += 1;
        }
    }
    assert(seen == "10 20 21 ");
}

let counter = 0;

function count(): i32 {
    unsafe {
        counter += 1;
        return counter;
    }
}

test "mutable globals" {
    const before = count();
    assert(count() == before + 1);
}

function half(value: i32): Result<i32, String> {
    if (value % 2 != 0) { return Err(`${value} is odd`); }
    return Ok(value / 2);
}

test "unwrapping results" {
    assert(half(6)! + 1 == 4);
    const half_ = half(8);
    assert(half_! == 4);
}

test "deferred statements have their own scope" {
    let order = Vector<i32>.new();
    const add = (value: i32): void => order.push(value);
    {
        defer defer add(3);
        defer const _unused = String.from("x");
        defer { defer { add(2); } add(1); }
        add(0);
    }
    assert(order == [0, 1, 2, 3]);
}

function deep(x: &&i32): i32 { return **x + 0; }

test "two borrows at once" {
    const x = 4;
    const list: Vector<(&&i32) | null> = Vector.from([Some(&&x), null]);
    assert(deep(&&x) == 4 && x > 3 && deep(&&x) < 5 && list.length == 2);
}

struct Shelf {
    items: Vector<i32>;

    @caller
    function item(self: &Shelf, index: usize): i32 { return self.items[index]; }
}

@caller
function required<T>(value: T | null): T {
    return value.expect("a value is required");
}

test "functions that report failures at their call" {
    const shelf = Shelf { items: Vector.from([4, 5]) };
    const read: (usize) => i32 = (index) => shelf.item(index);
    const unwrap: (i32 | null) => i32 = required;
    assert(shelf.item(1) == 5 && read(0) == 4 && required(Some(3)) == 3 && unwrap(6) == 6);
}

test "loop variables that change" {
    let total = 0;
    for (let i of 0..3) {
        i *= 2;
        total += i;
    }
    for (let text of [String.from("a"), String.from("b")].toVector().intoIterator()) {
        text.push("!");
        total += text.length as i32;
    }
    assert(total == 10);
}

const LOW: u8 = 3;
const HIGH: u8 = 9;
const PLAIN: u8 = 40;
const STOP = "stop";

function classify(value: u8): str {
    return match (value) {
        LOW => "low",
        HIGH | PLAIN => "high",
        LOW..HIGH => "between",
        other if (other > 100) => "large",
        _ => "other",
    };
}

test "patterns that name constants" {
    const words: [str; 6] = [classify(3), classify(9), classify(40), classify(5), classify(200), classify(50)];
    assert(words == ["low", "high", "high", "between", "large", "other"]);
    const inside = match (Some(HIGH)) { Some(LOW) => 1, Some(HIGH) => 2, Some(_) => 3, None => 4 };
    const text = String.from("stop");
    const command = match (&text) { STOP => 1, _ => 2 };
    assert(inside == 2 && command == 1);
}

const LONG_TEXTS: []str = [`first
second`, "third"];

test "templates without values are plain texts" {
    const short: str = `x`;
    const list: []str = [`q`, "z"];
    assert(LONG_TEXTS[0].lines().count() == 2 && short == "x" && list[0] == "q");
    const owned: String = `y`;
    assert(owned == "y");
}

function countdown(start: i32): i32 {
    let (rest, steps) = (start, 0);
    while (rest > 0) {
        match (rest % 3) {
            0 => if (rest > 5) { rest -= 3; } else if (rest == 3) { rest = 0; },
            1 => if (rest > 0) { rest -= 1; },
            _ => rest -= 1,
        }
        steps += 1;
        if (steps > 50) { break; }
        const half = match (rest) { 0 => if (steps > 1) { 1 } else { 2 }, _ => if (rest > 2) { 3 } else { 4 } + 1 };
        assert(half > 0);
    }
    return steps;
}

test "an if without else as an arm" {
    assert(countdown(7) == 3);
}

function checked(value: i32): Result<void, String> {
    // The closure knows which result is expected.
    return withValue(value, (n) => {
        if (*n > 9) { return Err(`${n} is too large`); }
        return Ok();
    });
}

function withValue<R>(value: i32, use: (&i32) => R): R { return use(&value); }

test "closures know the expected result" {
    assert(checked(5).isOk() && checked(10).err() == Some("10 is too large".toString()));
}

function given(isThere: bool): i32 | null { return isThere ? 7 : null; }

test "a branch that is null makes the value optional" {
    const yes = given(true) != null;
    const first = yes ? 1 : null;
    const second = yes ? null : 1;
    const third = match (first) { Some(1) => null, _ => 5 };
    const fourth = match (first) { Some(1) => given(true), _ => null };
    const fifth = if (yes) { "text" } else { null };
    assert(first! == 1 && second == null && third == null && fourth! == 7 && fifth! == "text");
    assert((given(false) ?? (yes ? given(true) : null) ?? 1) == 7);
    assert((given(false) ?? match (yes) { true => null, _ => 3 } ?? 2) == 2);
}

function positive(value: i32): Result<void, String> {
    if (value == 0) { return; }
    if (value < 0) { return Err(`${value} is negative`); }
}

test "a function that only reports failures needs no Ok at its end" {
    assert(positive(0).isOk() && positive(1).isOk() && positive(-1).isErr());
    const check: (i32) => Result<void, String> = (value) => { positive(value)?; };
    assert(check(1).isOk() && check(-1).isErr());
}

function twice<R>(run: move (i32) => R): (R, R) { return (run(1), run(2)); }
function halved(value: i32): f64 { return value as f64 / 2.0; }

test "a function stands for an owned function of any result" {
    assert(twice(halved) == (0.5, 1.0));
}
