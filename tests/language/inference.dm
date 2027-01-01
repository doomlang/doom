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

enum Color implements Equal, Hashable { Red, Green, Mixed(share: i32) }

struct Spot implements Equal { x: i32; y: i32; }

test "lists are searched with anything that compares to their items" {
    const names = Vector.of([`a`, `b`]);
    const wanted = "b";
    assert(names.contains(wanted) && names.contains("a") && !names.contains(`c`));
    assert(names.indexOf("b") == 1 && names.indexOf(&names[0]) == 0);
    assert(["x", "y"].contains(&`y`));
}

test "plain values take the type of what is searched" {
    const bytes: [u8; 3] = [1, 2, 3];
    assert(bytes.contains(2) && bytes.contains(&3) && !bytes.contains(4));
    const maybe: [u8 | null; 2] = [1, null];
    assert(maybe.contains(null) && maybe.contains(1) && !maybe.contains(2));
    assert([(1 as u8, "a")].contains((1, "a")));
    const colors = [Color.Red, Color.Mixed(3)];
    assert(colors.contains(Red) && colors.contains(&Mixed(3)) && !colors.contains(Green));
    assert([Spot { x: 1, y: 2 }].contains({ x: 1, y: 2 }));
    let counts = Map<Color, i32>.new();
    counts.set(Mixed(1), 5);
    assert(counts.has(Mixed(1)) && !counts.has(Red));
}

test "numbers take the type of the keys and items they are compared with" {
    const places = Map<u64, str>.from([(5, "a")]);
    const id = 5;
    assert(places.get(id) == &"a");
    const wanted = 2;
    const bytes: [u8; 2] = [1, 2];
    assert(bytes.contains(wanted));
}

function pair<A, B = A>(left: A, right: B): (A, B) { return (left, right); }

test "two different numbers are fine where nothing compares them" {
    const small = 1;
    const price: f64 = 1.5;
    const other: u8 = 7;
    assert(pair(small, other) == (1, 7));
    const narrow: i8 = -1;
    assert(pair(pair(small, narrow).0, price).1 == 1.5);
}

struct Shelf<K, V> { keys: Vector<K>; values: Vector<V>; limit: usize; }

extend<K extends Equal, V> Shelf<K, V> {
    function new(limit: usize): Shelf<K, V> { return { keys: Vector.new(), values: Vector.new(), limit }; }

    function put(self: &mut Shelf<K, V>, key: K, value: V): void {
        if (self.keys.length == self.limit) { return; }
        self.keys.push(key);
        self.values.push(value);
    }
}

test "later uses decide the types of values from an extension" {
    let shelf = Shelf.new(2);
    shelf.put("a", 1.5);
    shelf.put("b", 2.5);
    shelf.put("c", 3.5);
    assert(shelf.keys.length == 2 && shelf.values[1] == 2.5);
}

interface Start { function start(): Self; }
extend i32 implements Start { function start(): i32 { return 1; } }
extend u16 implements Start { function start(): u16 { return 2; } }

function attempt<T extends Start>(works: bool): Result<T, String> { return works ? Ok(T.start()) : Err("no".toString()); }
function maybe<T extends Start>(works: bool): T | null { return works ? Some(T.start()) : null; }
async function eventually<T extends Start>(works: bool): Result<T, String> { return attempt(works); }
async function plain<T extends Start>(): T { return T.start(); }

function tried(): Result<u16, String> {
    const first: u16 = attempt(true)?;
    const second: i32 | null = attempt(true)?;
    assert(second == 1);
    return Ok(first);
}

test "operators say what is inside of a result" {
    const unwrapped: u16 = maybe(true)!;
    const replaced: u16 = maybe(false) ?? 7;
    const expected: i32 = attempt(true).expect("works");
    const ignored: i32 = attempt(false).ok() ?? 9;
    assert((unwrapped, replaced, expected, ignored) == (2, 7, 1, 9));
    assert(tried() == Ok(2));
    const port: u16 = "80".parseInteger() ?? 8080;
    const count = "x".parseInteger() ?? 3 as u8;
    assert(port == 80 && count == 3);
}

test "operators say what is inside of a future" {
    const first: u16 = await plain();
    const second: i32 = (await eventually(true))!;
    const third: i32 = (await eventually(true)).expect("works");
    assert((first, second, third) == (2, 1, 1));
}
