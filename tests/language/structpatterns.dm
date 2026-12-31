// Patterns that take structs apart.
import { Map } from "std/map";

struct Point implements Copy { x: i32; y: i32; }

struct Person implements Clone { name: String; home: Point; tags: Vector<String>; }

struct Pair<T> { first: T; second: T; }

enum Shape { Dot(at: Point), Line(from: Point, to: Point) }

function anna(): Person {
    return Person { name: String.from("Anna"), home: Point { x: 1, y: 2 }, tags: Vector.from([String.from("a")]) };
}

test "names the fields of a value" {
    const { x, y: height } = Point { x: 3, y: 4 };
    assert(x == 3 && height == 4);
    const { name, home: { y } } = anna();
    const owned: String = name;
    assert(owned == "Anna" && y == 2);
    let { x: counter } = Point { x: 1, y: 0 };
    counter += 1;
    assert(counter == 2);
    const {} = anna();
    const ({ x: a }, _) = (Point { x: 9, y: 0 }, 1);
    assert(a == 9);
}

test "borrows from a reference" {
    let person = anna();
    {
        const { name, tags } = &person;
        assert(name.length == 4 && tags.length == 1);
        const { name: changed, home: { x } } = &mut person;
        changed.push("!");
        *x = 7;
    }
    assert(person.name == "Anna!" && person.home.x == 7);
}

test "works in loops" {
    let points = [Point { x: 1, y: 2 }, Point { x: 3, y: 4 }];
    let sum = 0;
    for (const { x, y } of points) { sum += *x * *y; }
    assert(sum == 14);
    for (const { x } of &mut points) { *x = 0; }
    assert(points[1].x == 0);
    let people = Map<i32, Person>.new();
    people.set(1, anna());
    for (const (id, { name, home: { x } }) of &people) { assert(*id == 1 && name == "Anna" && *x == 1); }
    for (const { name } of Vector.from([anna(), anna()]).intoIterator()) { assert(name == "Anna"); }
    const references = Vector.from([&points[0], &points[1]]);
    for (const { y } of &references) { sum += *y; }
    assert(sum == 20);
}

function describe(shape: &Shape): String {
    return match (shape) {
        Dot({ x: 0, y: 0 }) => String.from("the middle"),
        Dot({ x: 0, y }) => `above ${y}`,
        Dot({ x, y: 1..=9 }) if (*x > 5) => `right ${x}`,
        Dot(_) => String.from("a dot"),
        Line({ x }, { x: right }) => `from ${x} to ${right}`,
    };
}

test "compares fields in a match" {
    assert(describe(&Shape.Dot(Point { x: 0, y: 0 })) == "the middle");
    assert(describe(&Shape.Dot(Point { x: 0, y: 3 })) == "above 3");
    assert(describe(&Shape.Dot(Point { x: 6, y: 3 })) == "right 6");
    assert(describe(&Shape.Dot(Point { x: 6, y: 0 })) == "a dot");
    assert(describe(&Shape.Line(Point { x: 6, y: 0 }, Point { x: 8, y: 0 })) == "from 6 to 8");
    const kind = match (anna()) { { name: "Bob" } => 1, { name: "Anna", tags } => tags.length as i32, _ => 0 };
    assert(kind == 1);
    const pair = Pair<bool> { first: true, second: false };
    const answer = match (pair) {
        { first: true, second: true } => 2,
        { first: false, second: true } | { second: false, first: _ } => 1,
        { first: false, second: false } => 0,
    };
    assert(answer == 1);
}

struct Link { name: String; previous: i32; next: i32; }

test "names for plain fields leave the value whole" {
    let links = Vector.of([Link { name: "a".toString(), previous: 1, next: 2 }]);
    const { previous, next } = links[0];
    links[0].next = 5;
    assert(previous == 1 && next == 2 && links[0].name == "a");
    const pair = (Link { name: "b".toString(), previous: 3, next: 4 }, 7);
    const ({ next: after }, number) = pair;
    assert(after == 4 && number == 7 && pair.0.name == "b");
}

struct Style implements Clone { font: String; size: i32 = 12; bold: bool = false; }
struct Sized<T> { value: T; size: i32; }

function larger(style: &Style): Style { return Style { ...style.clone(), size: style.size * 2 }; }

test "a literal takes other fields from a value" {
    const text = Style { font: "Inter".toString(), bold: true };
    const title = larger(&text);
    assert(title.font == "Inter" && title.size == 24 && title.bold);
    // Only the fields that are taken move.
    const code = Style { ...text, font: "Mono".toString() };
    assert(code.font == "Mono" && code.bold && text.font == "Inter");
    const made = Style { ...Style { font: "Made".toString() }, size: 1 };
    assert(made.font == "Made" && made.size == 1);
    const sized = Sized { ...Sized { value: "x", size: 1 }, size: 2 };
    assert(sized.value == "x" && sized.size == 2);
}

function change(sized: &mut Sized<i32>): i32 {
    sized.value = 9;
    return sized.size + 1;
}

test "values of a literal see its base before the change" {
    let counted = Sized { value: 1, size: 1 };
    const next = Sized { ...counted, size: change(&mut counted) };
    assert(next.value == 1 && next.size == 2 && counted.value == 9);
}
