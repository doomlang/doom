// Methods and fields of values that a holder such as `Box` lends.
import { assertEqual } from "std/testing.dm";
import { Box, Cell, Owned, Rc } from "std/box.dm";
import { Map } from "std/map.dm";
import { Arc, Mutex } from "std/sync.dm";

interface Shape {
    function area(self: &Self): f64;
    function grow(self: &mut Self, factor: f64): void;
}

struct Square implements Shape {
    side: f64;
    names: Vector<String>;

    function new(side: f64): Square { return Square { side: side, names: Vector.new() }; }
    function area(self: &Square): f64 { return self.side * self.side; }
    function grow(self: &mut Square, factor: f64): void { self.side *= factor; }
}

function areaOf(square: &Square): f64 { return square.area(); }
function double(square: &mut Square): void { square.side *= 2.0; }
function areaOfShape(shape: &dyn Shape): f64 { return shape.area(); }
function lengthOf(text: str): usize { return text.length; }
function sum(values: []i32): i32 { return values.iterate().sum(); }

test "methods and fields of a value in a box" {
    let box = Box.new(Square.new(2.0));
    assertEqual(box.area(), 4.0);
    assertEqual(box.side, 2.0);
    box.grow(2.0);
    box.side += 1.0;
    assertEqual(box.side, 5.0);
    box.names.push(String.from("a"));
    box.names[0].push("b");
    assertEqual(box.names[0].asStr(), "ab");
    assertEqual(box.names.length, 1 as usize);
    const side = &mut box.side;
    *side = 1.0;
    assertEqual(box.area(), 1.0);
}

test "a holder passes as a reference to its value" {
    let box = Box.new(Square.new(2.0));
    assertEqual(areaOf(&box), 4.0);
    double(&mut box);
    assertEqual(areaOf(&box), 16.0);
    assertEqual(areaOfShape(&box), 16.0);
    let owned = Owned<dyn Shape>.from(Square.new(3.0));
    assertEqual(areaOfShape(&owned), 9.0);
    const shared = Rc.new(Square.new(1.0));
    assertEqual(areaOf(&shared), 1.0);
    const text = Box.new(String.from("hello"));
    assertEqual(lengthOf(&text), 5 as usize);
    const list = Box.new(Vector.from([1, 2, 3]));
    assertEqual(sum(&list), 6);
}

test "lists of different shapes" {
    let shapes = Vector<Owned<dyn Shape>>.new();
    shapes.push(Owned.from(Square.new(1.0)));
    shapes.push(Owned.from(Square.new(2.0)));
    shapes[0].grow(3.0);
    for (const shape of &mut shapes) { shape.grow(2.0); }
    assertEqual(shapes.iterate().map((shape) => shape.area()).sum(), 52.0);
}

struct Node {
    value: i32;
    next: Rc<Node> | null;
    visits: Cell<i32>;
}

test "shared nodes" {
    const last = Rc.new(Node { value: 2, next: null, visits: Cell.new(0) });
    const first = Rc.new(Node { value: 1, next: last.share(), visits: Cell.new(0) });
    if (first.next != null) {
        first.next!.visits.update((count) => { *count += 1; });
        assertEqual(first.next!.value, 2);
    }
    assertEqual(last.visits.get(), 1);
    assertEqual(last.owners(), 2 as usize);
}

struct Counter { total: i32; words: Map<String, i32>; }

test "guards of a mutex" {
    const counter = Arc.new(Mutex.new(Counter { total: 0, words: Map.new() }));
    counter.lock().total += 5;
    {
        let guard = counter.lock();
        guard.total += 1;
        guard.words.set(String.from("a"), 1);
        guard.words["b".toString()] = 2;
    }
    assertEqual(counter.lock().total, 6);
    assertEqual(counter.lock().words.length, 2 as usize);
    const number = Mutex.new(1);
    *number.lock() += 1;
    assertEqual(*number.lock(), 2);
}

test "items of lists in holders" {
    let list = Box.new(Vector.from([3, 1, 2]));
    list[0] += 10;
    list.push(5);
    list.sort();
    assertEqual(list[3], 13);
    assertEqual(list[1..3].length, 2 as usize);
    assertEqual(list.length, 4 as usize);
    let grid = Box.new(Vector.of([Vector.of([2, 1])]));
    grid[0].sort();
    assertEqual(grid[0][0], 1);
    let plain = Vector.of([Vector.of([2, 1])]);
    plain[0].sort();
    assertEqual(plain[0][0], 1);
    let nested = Box.new(Box.new(Vector.from([1])));
    nested.push(2);
    nested[1] = 7;
    assertEqual(nested[1], 7);
    let total = 0;
    for (const item of &mut nested) { *item += 1; }
    for (const item of nested) { total += *item; }
    assertEqual(total, 10);
}

struct Meters { place: i32; }

test "private fields of the holder do not hide those of the value" {
    let box = Box.new(Meters { place: 1 });
    box.place = 2;
    assertEqual(box.place, 2);
}

struct Lazy<T> implements Holder<T> {
    private inner: T;
    function get(self: &Lazy<T>): &T { return &self.inner; }
}

test "own holders" {
    const lazy = Lazy<String> { inner: String.from("abc") };
    assertEqual(lazy.toUpperAscii().asStr(), "ABC");
    assert(lazy.startsWith("a"));
}

test "a holder whose type comes later" {
    let list = Box.new(Vector.new());
    list.push(1);
    list.push(2);
    assertEqual(list.length, 2 as usize);
}

test "holders print, compare, and hash what they hold" {
    const shared = Rc.new(`x`);
    assertEqual(`${shared} ${Arc.new(5)} ${Box.new([1, 2])}`, "x 5 [1, 2]");
    assert(shared == Rc.new(`x`) && Arc.new(2) < Arc.new(3) && Box.new(3) > Box.new(1));
    let places = Map<Rc<String>, i32>.new();
    places.set(shared.share(), 4);
    assertEqual(*places.get(&shared)!, 4);
}
