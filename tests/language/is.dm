// Patterns as conditions: `value is pattern`.
import { Mutex } from "std/sync";
import { assertText } from "std/testing";

enum Shape {
    Circle(radius: i32),
    Square(side: i32),
    Named(name: String),
    Empty,
}

struct Point {
    x: i32;
    y: i32;
}

const LIMIT = 9;

struct Noisy {
    count: *mut i32;

    function drop(self: &mut Noisy): void {
        unsafe { *self.count += 1; }
    }
}

function make(count: &mut i32, exists: bool): Noisy | null {
    return exists ? Some(Noisy { count: count }) : null;
}

function describe(shape: &Shape): String {
    if (shape is Circle(radius) && *radius > 10) { return "large circle".toString(); }
    if (shape is Circle(_) | Square(_)) { return "small".toString(); }
    if (!(shape is Named(name))) { return "nothing".toString(); }
    return name.clone();
}

test "patterns give a bool" {
    const shape = Shape.Circle(3);
    assert(shape is Circle(_));
    assert(!(shape is Empty));
    const letter = 'k';
    const isLetter = letter is 'a'..='z' | 'A'..='Z';
    assert(isLetter);
    assert(-1 is -1 && 9 is LIMIT && "yes" is "yes" | "no");
    assert(Point { x: 0, y: 4 } is { x: 0 });
    assert((1, 2) is (1, _));
    assert(1 + 2 is 3 == true);
    const large = shape is Circle(radius) && radius > 2;
    assert(large);
    const none: i32 | null = null;
    assert(none is null);
}

test "names live where the pattern matches" {
    assertText(describe(&Shape.Circle(11)), "large circle");
    assertText(describe(&Shape.Square(1)), "small");
    assertText(describe(&Shape.Named("tree".toString())), "tree");
    assertText(describe(&Shape.Empty), "nothing");
    const (a, b) = (Shape.Circle(1), Shape.Square(2));
    let sum = 0;
    if (a is Circle(x) && b is Square(y)) { sum = x + y; } else { sum = -1; }
    assert(sum == 3);
    if (!(a is Circle(x)) || !(b is Square(y))) { panic("both match"); }
    assert(x + y == 3);
    if (a is Square(x) || b is Circle(x)) { panic("none matches"); }
    const size = a is Circle(x) ? x * 10 : 0;
    assert(size == 10);
    const other = if (b is Circle(x)) { x } else if (b is Square(x)) { x + 5 } else { 0 };
    assert(other == 7);
}

test "values move out of what a pattern takes" {
    const shape = Shape.Named("river".toString());
    let kept = String.new();
    if (shape is Named(name)) { kept = name; }
    assertText(kept, "river");
    let items = Vector.from(["a".toString(), "b".toString()]);
    let joined = String.new();
    while (items.pop() is Some(item)) {
        if (item == "never") { continue; }
        joined.push(&item);
    }
    assertText(joined, "ba");
    for (let left = Some(3); left is Some(n) && n > 0; left = left.map((n) => n - 1)) { joined.push("."); }
    assertText(joined, "ba...");
}

test "patterns change what they refer to" {
    let shape = Shape.Circle(1);
    if (&mut shape is Circle(radius)) { *radius += 4; }
    assert(shape is Circle(5));
    let value = Some(1);
    // The name keeps the number from the moment of the comparison.
    if (value is Some(n) && value.take() is Some(_) && n == 1) { assert(n == 1 && value == null); }
}

test "temporaries end with the statement" {
    let count = 0;
    if (make(&mut count, true) is Some(noisy)) {
        assert(count == 0);
        const _ = &noisy;
    }
    assert(count == 1);
    if (make(&mut count, false) is Some(_)) { panic("nothing there"); }
    assert(count == 1);
    let rounds = 0;
    while (rounds < 5 && make(&mut count, rounds < 4) is Some(noisy)) {
        rounds += 1;
        if (rounds == 2) { continue; }
        if (rounds == 3) { break; }
        const _ = noisy;
    }
    assert(rounds == 3 && count == 4);
    const mutex = Mutex.new(Some(4));
    if (mutex.lock().get() is Some(n)) { assert(*n == 4); }
    assert(mutex.lock().get() is Some(4));
}

test "patterns work in guards of match" {
    const pair = (Some(4), Some(5));
    const result = match (1) {
        1 if (pair.0 is Some(n) && n > 4) => n,
        1 if (pair.1 is Some(n) && n > 4) => n * 2,
        _ => 0,
    };
    assert(result == 10);
}

test "'is' can still be a name" {
    const is = 4;
    assert(is - 1 == 3 && is is 4);
}

function parse(text: str): Result<i32 | null, String> {
    return text.isEmpty() ? Ok(null) : Ok(text.parseI32());
}

function isLarge(text: str): Result<bool, String> {
    return Ok(parse(text)? is Some(n) && n > 9);
}

test "'is' follows a question mark" {
    assert(isLarge("12")! && !isLarge("3")! && !isLarge("")!);
    const is = 1;
    assert((true ? is : 2) == 1);
}
