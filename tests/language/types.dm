// Structs, enums, generics, interfaces, and closures.
import { IoError } from "std/os";

struct Point {
    x: i32;
    y: i32;

    function sum(self: &Point): i32 {
        return self.x + self.y;
    }

    function move(self: &mut Point, dx: i32): void {
        self.x += dx;
    }
}

enum Expression {
    Number(value: i32),
    Add(left: Vector<Expression>),
    Negate(inner: Vector<Expression>),

    function evaluate(self: &Expression): i32 {
        return match (self) {
            Number(value) => *value,
            Add(items) => {
                let total = 0;
                for (const item of items) { total += item.evaluate(); }
                total
            },
            Negate(items) => -items[0].evaluate(),
        };
    }
}

enum Level {
    Low = 1,
    High = 10,
    Top,
}

interface Shape {
    function area(self: &Self): f64;

    function describe(self: &Self): String {
        return `area ${self.area()}`;
    }
}

struct Square implements Shape {
    side: f64;

    function area(self: &Square): f64 {
        return self.side * self.side;
    }
}

struct Circle implements Shape {
    radius: f64;

    function area(self: &Circle): f64 {
        return 3.0 * self.radius * self.radius;
    }

    function describe(self: &Circle): String {
        return String.from("circle");
    }
}

struct Stack<T> {
    items: Vector<T>;

    function new(): Stack<T> {
        return Stack<T> { items: Vector.new() };
    }

    function push(self: &mut Stack<T>, item: T): void {
        self.items.push(item);
    }
}

extend<T extends Display> Stack<T> {
    function show(self: &Stack<T>): String {
        return self.items.join("|");
    }
}

function largest<T extends Ordered & Copy>(items: []T): T | null {
    if (items.isEmpty()) { return null; }
    let best = items[0];
    for (const item of items) {
        if (item.compare(&best) > 0) { best = *item; }
    }
    return best;
}

test "structs" {
    let point = Point { x: 1, y: 2 };
    point.move(4);
    const copy = point;
    point.x = 0;
    assert(copy.sum() == 7 && point.sum() == 2, "methods and copies");
}

test "recursive enums" {
    const tree = Expression.Add(Vector<Expression>.new());
    assert(tree.evaluate() == 0, "empty");
    let inner = Vector<Expression>.new();
    inner.push(Expression.Number(5));
    let items = Vector<Expression>.new();
    items.push(Expression.Number(2));
    items.push(Expression.Negate(inner));
    assert(Expression.Add(items).evaluate() == -3, "nested");
}

test "explicit discriminants" {
    assert(Level.Low as i32 == 1 && Level.Top as i32 == 11, "values");
    assert(Level.Low < Level.High && Level.High != Level.Top, "comparison");
}

test "dynamic interfaces" {
    const square = Square { side: 2.0 };
    const circle = Circle { radius: 1.0 };
    const shapes: [&dyn Shape; 2] = [&square, &circle];
    let text = String.new();
    for (const shape of shapes) {
        text.push(shape.describe());
        text.push(";");
    }
    assert(text == "area 4.0;circle;", text.asStr());
}

test "generics" {
    let stack = Stack<i32>.new();
    stack.push(1);
    stack.push(2);
    assert(stack.show() == "1|2", "extension with a bound");
    assert(largest(&[3, 9, 4])! == 9, "inference");
    assert(largest<f64>(&[]) == null, "empty");
}

function apply(value: i32, change: (i32) => i32): i32 {
    return change(value);
}

function double(value: i32): i32 {
    return value * 2;
}

test "closures" {
    const offset = 10;
    assert(apply(1, (x) => x + offset) == 11, "capture");
    assert(apply(4, double) == 8, "function as a value");
    let total = 0;
    [1, 2, 3].forEach((x) => { total += *x; });
    assert(total == 6, "mutable capture");
    const add = (a: i32, b: i32): i32 => a + b;
    assert(add(2, 3) == 5, "explicit types");
    const nested = (x: i32) => {
        const inner = (y: i32) => x * y + offset;
        return inner(3);
    };
    assert(nested(2) == 16, "nested captures");
}

test "optional values" {
    const some: i32 | null = 5;
    const none: i32 | null = null;
    assert(some! == 5 && none == null, "values");
    assert((none ?? 7) == 7 && (some ?? 7) == 5, "fallback");
    if (some != null) { assert(some + 1 == 6, "narrowing"); }
    const length = (text: str | null): usize => {
        if (text == null) { return 0; }
        return text.length;
    };
    assert(length("abc") == 3 && length(null) == 0, "narrowing after a return");
}

function parse(text: str): Result<i32, String> {
    const value = text.parseI32();
    if (value == null) { return Err(`bad number '${text}'`); }
    return Ok(value);
}

function addTexts(a: str, b: str): Result<i32, String> {
    return Ok(parse(a)? + parse(b)?);
}

test "results" {
    assert(addTexts("2", "40").expect("numbers") == 42, "success");
    match (addTexts("2", "x")) {
        Ok(_) => panic("expected an error"),
        Err(message) => assert(message == "bad number 'x'", message.asStr()),
    }
}

test "patterns" {
    const values = [(1, true), (2, false), (15, true)];
    let text = String.new();
    for (const value of values) {
        text.push(match (value) {
            (1, _) => "one ",
            (2..=9, flag) => *flag ? "small+ " : "small ",
            (_, true) => "big ",
            _ => "other ",
        });
    }
    assert(text == "one small big ", text.asStr());
    const word = match ("b") { "a" | "b" => 1, _ => 2 };
    assert(word == 1, "string alternatives");
}

type Checked<T> = Result<T, String>;

function failed<T>(message: str): Checked<T> {
    return Err(String.from(message));
}

test "inference through aliases" {
    const parse = (text: str): Checked<i32> => {
        if (text.isEmpty()) { return failed("empty"); }
        return Ok(1);
    };
    assert(parse("").isErr() && parse("x").isOk(), "result");
}

function adder(amount: i32): move (i32) => i32 {
    return move (x) => x + amount;
}

function twice(change: (i32) => i32, value: i32): i32 {
    return change(change(value));
}

struct Button {
    label: String;
    handlers: Vector<move (str) => String>;
}

test "closures that own their captures" {
    const add = adder(5);
    assert(add(1) == 6 && twice(add, 0) == 10 && twice(&add, 1) == 11, "returned");
    let count = 0;
    let next = move (): i32 => {
        count += 1;
        return count;
    };
    assert(next() == 1 && next() == 2 && count == 0, "own state");
    let button = Button { label: String.from("ok"), handlers: Vector.new() };
    const greeting = String.from("hi");
    button.handlers.push(move (name) => `${greeting} ${name}`);
    button.handlers.push((name) => String.from(name));
    let text = String.new();
    for (const handler of &button.handlers) { text.push(handler(&button.label)); }
    assert(text == "hi okok", text.asStr());
}

function wordsFor(kind: i32): []str {
    return match (kind) {
        0 => ["zero", "null"],
        1 => ["one"],
        _ => [],
    };
}

test "slices of literals live as long as the program" {
    assert(wordsFor(0) == ["zero", "null"]);
    assert(wordsFor(1).length == 1 && wordsFor(2).length == 0);
    const table: []i64 = [-1, 2, 9223372036854775807];
    assert(table[0] == -1 && table[2] > 2);
}

test "containers compare with slices and literals" {
    const items = Vector.from([1 as u8, 2, 3]);
    assert(items == [1, 2, 3]);
    assert(items != [1, 2]);
    assert(items == items.asSlice() && items[1..] == [2, 3]);
    const fixed: [u8; 3] = [1, 2, 3];
    assert(fixed == items && items == fixed && fixed == [1, 2, 3]);
}

function sumOf(values: []f32): f32 {
    let sum: f32 = 0.0;
    for (const value of values) { sum += *value; }
    return sum;
}

test "repeated values adopt the element type of a slice" {
    assert(sumOf([0.5; 4]) == 2.0);
}

function parsed(text: str): Result<i64, String> {
    const list: Result<i64, IoError> = text == "?" ? Err(IoError.NotFound) : Ok(1);
    return Ok(list? + text.parseI64().okOr("no number")?);
}

test "errors turn into text" {
    assert(parsed("4") == Ok(5) && parsed("x").err()! == "no number" && parsed("?").err()! == `${IoError.NotFound}`);
}

test "closures that return tuples" {
    const pair = (a: i32): (i32, i32) => (a, a + 1);
    const apply = (a: i32): ((i32) => i32) => (b) => b + 1;
    assert(pair(1) == (1, 2) && apply(1)(2) == 3);
}

struct Entry implements Clone, Display, Equal, Hashable, Ordered { name: String | null; size: i32 | null; }

test "optional values print, hash, and compare" {
    const first = Entry { name: null, size: 3 };
    const second = Entry { name: String.from("a"), size: null };
    assert(`${first} ${second}` == "Entry { name: null, size: 3 } Entry { name: a, size: null }", `${first} ${second}`);
    assert(first < second && first.hash(1) != second.hash(1) && first.hash(1) == first.clone().hash(1));
    const list = [first.clone(), second.clone()];
    assert(list.filter((entry) => entry.size == null) == [second]);
}

test "closures that return null first" {
    const half = (value: i32) => {
        if (value % 2 != 0) { return null; }
        return Some(value / 2);
    };
    assert(half(8) == 4 && half(7) == null);
    const name = (value: i32) => {
        if (value < 0) { return null; }
        if (value == 0) { return "zero"; }
        return "many";
    };
    assert(name(-1) == null && name(0) == "zero" && name(5) == "many");
}

function elementOf<T>(items: []T, index: usize): (&T) | null { return &items[index]; }

test "optional references to references" {
    const (a, b) = (1, 2);
    const items: Vector<&i32> = Vector.from([&a, &b]);
    assert(**elementOf(&items, 1)! == 2);
    assert(**items.asSlice().get(0)! == 1 && items.asSlice().get(2) == null);
    assert(**items.asSlice().find((item) => **item == 2)! == 2);
    assert(**items.asSlice().last()! == 2);
}

function applyTo<R>(value: i32, work: (i32) => R): R { return work(value); }

test "closures with a type for the result" {
    assert(applyTo(1, (x): i64 => 2) == 2);
    const found = applyTo(1, (x): Result<i32, String> | null => { if (x > 1) { return null; } return Some(Ok(x)); });
    assert(found!.isOk());
    const (a, b) = (3, 4);
    assert((a > b ? (a) : b) == 4);
}
