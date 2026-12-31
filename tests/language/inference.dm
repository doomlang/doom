// Variables whose types later statements decide.
import { run, yieldNow } from "std/async";

struct Stack<T> {
    items: Vector<T>;

    function new(): Stack<T> { return Stack { items: Vector.new() }; }
    function add(self: &mut Stack<T>, item: T): void { self.items.push(item); }
}

function sum(values: []u8): u32 { return values.iterate().map((value) => *value as u32).sum(); }

test "a method decides" {
    let numbers = Vector.new();
    numbers.push(1);
    numbers.push(2);
    assert(numbers[1] == 2);
    let names = Map.new();
    names.set("a".toString(), 1.5);
    assert(*names.get("a")! == 1.5);
    let stack = Stack.new();
    stack.add(("x", true));
    assert(stack.items[0].0 == "x");
}

test "a function, an assignment, or a result decides" {
    let bytes = Vector.new();
    // The type of a plain number comes from the parameter below.
    bytes.push(200);
    bytes.push(100);
    assert(sum(&bytes) == 300);
    const make = (): Vector<u16> => {
        let made = Vector.new();
        made.push(7);
        return made;
    };
    assert(make()[0] == 7 as u16);
    let floats = Vector.new();
    floats.push(1);
    floats.push(2.5);
    assert(floats[0] == 1.0);
}

test "the use can be inside of loops and closures" {
    let words = Vector.new();
    for (const word of "a b c".words()) {
        if (words.length < 2) { words.push(word.toUpperAscii()); }
    }
    assert(words.join("") == "AB");
    let squares = Vector.new();
    (1..4).forEach((n) => squares.push(n * n));
    assert(squares.iterate().map((n) => *n).sum() == 14);
}

test "null becomes an optional type" {
    let largest = null;
    for (const n of [3, 9, 4].iterate().map((n) => *n)) {
        if (largest == null || n > largest!) { largest = n; }
    }
    assert(largest! == 9);
    let found = null;
    const table = Map.from([("a", 1)]);
    if (table.length == 1) { found = table.get("a"); }
    assert(*found! == 1);
}

test "variables decide about each other" {
    let first = Vector.new();
    let second = Vector.new();
    first.push(5 as u64);
    second.push(first[0]);
    assert(second[0] == 5);
    let outer = Vector.new();
    let inner = Vector.new();
    inner.push("deep");
    outer.push(inner);
    assert(outer[0][0] == "deep");
    let groups = Vector.new();
    groups.push(Vector.new());
    groups[0].push(true);
    assert(groups[0][0]);
}

test "parts of a type are known before the rest" {
    let places = Map.new();
    places.set("x", (1 as u32, 0));
    const place = places.getMut("x")!;
    const next: u64 = 9;
    if (place.0 == 1) { place.1 = next; }
    assert(places.get("x")!.1 == next);
    let open = Vector.new();
    let marks = [false, false, false];
    open.push(2);
    marks[open[0]] = true;
    const top: u32 = open.pop()!;
    assert(top == 2 && marks[2]);
}

function collect<T extends Clone>(item: &T, count: usize): Vector<T> {
    let out = Vector.new();
    while (out.length < count) { out.push(item.clone()); }
    return out;
}

async function later(value: i32): i32 {
    let seen = Vector.new();
    await yieldNow();
    seen.push(value);
    await yieldNow();
    return seen[0];
}

test "in generic and in async functions" {
    assert(collect(&7, 2) == [7, 7]);
    assert(collect(&"a".toString(), 3).length == 3);
    assert(run(later(4)) == 4);
}

test "destructors and early returns stay as they are" {
    const count = (stop: bool): usize => {
        let list = Vector.new();
        defer { list.clear(); }
        if (stop) { return list.length; }
        list.push("text".toString());
        return list.length;
    };
    assert(count(true) == 0 && count(false) == 1);
}

struct User { name: String; age: i32; }

function applied(change: (i32) => i32): i32 { return change(4); }

test "calls decide about parameters of closures" {
    const add = (a, b) => a + b;
    assert(add(1, 2) == 3);
    const twice = (x) => x * 2;
    assert(applied(twice) == 8);
    const older = (user) => user.age + 1;
    assert(older(&User { name: "Ada".toString(), age: 36 }) == 37);
    const next = (x) => x + 1;
    const small: u8 = next(3);
    assert(small == 4);
    let seen = Vector.new();
    const see = (x) => { seen.push(x); };
    see(true);
    see(false);
    assert(seen.length == 2);
}
