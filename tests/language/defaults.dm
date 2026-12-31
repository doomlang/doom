// Default values of parameters.
const WIDTH = 3;

let calls = 0;

function next(): i32 {
    unsafe {
        calls += 1;
        return calls;
    }
}

function repeat(text: str, times: i32 = 2, separator: str = "-"): String {
    let out = String.from(text);
    for (const _ of 1..times) {
        out.push(separator);
        out.push(text);
    }
    return out;
}

function number(value: i32 = next()): i32 { return value; }
function wide(width: i32 = WIDTH * 2): i32 { return width; }
function list(items: []i32 = [1, 2], map: (i32) => i32 = (x) => x * 10): i32 { return items.map((x) => map(*x)).intoIterator().sum(); }
function fill<T extends Copy>(value: T, count: usize = 2, other: T | null = null): Vector<T> {
    let out = Vector<T>.new();
    for (const _ of 0..count) { out.push(value); }
    if (other != null) { out.push(other); }
    return out;
}

struct Box {
    size: i32;

    function new(size: i32 = 5): Box { return Box { size: size }; }
    function grown(self: &Box, by: i32 = 1, times: i32 = 1): i32 { return self.size + by * times; }
}

async function later(value: i32 = 4): i32 { return value; }

test "arguments that a call leaves out" {
    assert(repeat("a") == "a-a" && repeat("a", 3) == "a-a-a" && repeat("a", 2, "") == "aa");
    // Every call computes the value again.
    assert(number() == 1 && number(7) == 7 && number() == 2);
    // The names around the call do not count.
    const WIDTH = 100;
    assert(wide() == 6 && wide(WIDTH) == 100);
    const count = 9;
    const inner = () => wide() + count;
    assert(inner() == 15);
    assert(list() == 30 && list([5]) == 50 && list([5], (x) => x + 1) == 6);
    assert(fill(true).length == 2 && fill("a", 1, Some("b"))[1] == "b");
    assert(Box.new().size == 5 && Box.new(2).grown() == 3 && Box.new(2).grown(2, 3) == 8);
    assert(run(later()) == 4 && run(later(5)) == 5);
}

import { run } from "std/async";
