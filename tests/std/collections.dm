import { Set } from "std/set";
import { Deque } from "std/deque";
import { Heap, Reverse } from "std/heap";
import { Box, Cell, Owned, Rc, Weak } from "std/box";
import { Arena } from "std/arena";

test "vector operations" {
    let v = Vector.from([3, 1, 2]);
    v.push(5);
    v.insert(0, 9);
    assert(v == Vector.from([9, 3, 1, 2, 5]), `${v}`);
    assert(v.removeAt(1) == 3 && v.swapRemove(0) == 9, "removal");
    assert(v == Vector.from([5, 1, 2]), `${v}`);
    v.sort();
    assert(v.join(",") == "1,2,5", "sorted");
    assert(v.get(9) == null && *v.last()! == 5, "access");
    assert(v.map((x) => *x * 2).reduce(0, (a, x) => a + *x) == 16, "map and reduce");
    assert(v.filter((x) => *x % 2 == 1).length == 2, "filter");
    assert(v.binarySearch((x) => *x - 2)! == 1, "binary search");
    v.asMutSlice().reverse();
    assert(v[0] == 5 && v.contains(&2) && !v.contains(&7), "reverse");
}

test "filled vectors" {
    const names = Vector.filled("a".toString(), 3);
    assert(names.length == 3 && names[2] == "a" && Vector<i32>.filled(1, 0).isEmpty());
}

test "sorting is stable" {
    let items = Vector<(i32, i32)>.new();
    for (const i of 0..200) { items.push(((i * 7919) % 10, i)); }
    items.sortBy((a, b) => a.0 - b.0);
    for (const i of 1..items.length) {
        const (left, right) = (items[i - 1], items[i]);
        assert(left.0 < right.0 || left.0 == right.0 && left.1 < right.1, "order");
    }
}

test "map" {
    let map = Map<String, i32>.new();
    for (const i of 0..100) { map.set(`key${i}`, i); }
    assert(map.length == 100 && *map.get("key42")! == 42, "lookup by str");
    assert(map.set(String.from("key42"), 7)! == 42, "overwrite");
    for (const i of 0..50) { assert(map.remove(&`key${i}`) != null, "remove"); }
    assert(map.length == 50 && !map.has("key3") && map.has("key60"), "after removal");
    *map.getMut("key60")! += 1;
    let sum = 0;
    for (const (key, value) of map.iterate()) {
        assert(key.startsWith("key"), "key");
        sum += *value;
    }
    assert(sum == 3726, `${sum}`);
}

test "set" {
    let a = Set.from([1, 2, 3]);
    const b = Set.from([2, 3, 4]);
    assert(!a.add(2) && a.has(2) && a.length == 3, "add");
    assert(a.union(&b).length == 4 && a.intersection(&b) == Set.from([3, 2]), "algebra");
    assert(`${a.difference(&b)}` == "{1}", "difference");
    assert(a.remove(1) && a.isSubsetOf(&b), "remove");
}

test "deque" {
    let queue = Deque<String>.new();
    for (const i of 0..10) {
        queue.pushBack(`${i}`);
        if (i % 2 == 0) { queue.pushFront(`-${i}`); }
    }
    assert(queue.length == 15 && *queue.at(0) == "-8" && *queue.back()! == "9", "ends");
    assert(queue.popFront()! == "-8" && queue.popBack()! == "9", "pops");
    *queue.atMut(0) = String.from("x");
    assert(*queue.front()! == "x", "change");
    while (queue.popFront() != null) {}
    assert(queue.isEmpty(), "empty");
}

test "heap" {
    let heap = Heap<i32>.new();
    for (const x of [5, 1, 8, 3, 9, 2]) { heap.push(*x); }
    let text = String.new();
    while (true) {
        const top = heap.pop();
        if (top == null) { break; }
        text.push(`${top} `);
    }
    assert(text == "9 8 5 3 2 1 ", text.asStr());
    let smallest = Heap<Reverse<i32>>.new();
    for (const x of [5, 1, 8]) { smallest.push(Reverse<i32> { value: *x }); }
    assert(smallest.pop()!.value == 1, "reversed");
}

struct List {
    value: i32;
    next: Box<List> | null;
}

test "boxes build recursive types" {
    let list = List { value: 0, next: null };
    for (const i of 1..5) { list = List { value: i, next: Box.new(list) }; }
    let sum = 0;
    let at = &list;
    while (true) {
        sum = sum * 10 + at.value;
        match (&at.next) {
            Some(next) => { at = next.get(); },
            None => { break; },
        }
    }
    assert(sum == 43210, `${sum}`);
    let text = Box.new(String.from("a"));
    text.getMut().push("b");
    assert(text.unwrap() == "ab", "unwrap");
}

test "shared ownership" {
    let first = Rc.new(String.from("x"));
    first.getMut()!.push("y");
    const second = first.share();
    assert(first.getMut() == null && second.owners() == 2 && *second.get() == "xy", "shared");
    const weak = first.weak();
    assert(weak.upgrade() != null, "alive");
    const gone = (): Weak<i32> => {
        const temporary = Rc.new(1);
        return temporary.weak();
    };
    assert(gone().upgrade() == null, "destroyed");
}

test "cells" {
    const counter = Rc.new(Cell.new(1));
    const other = counter.share();
    counter.get().update((value) => { *value += 1; });
    assert(other.get().get() == 2 && other.get().replace(9) == 2 && counter.get().get() == 9, "shared change");
}

test "arena" {
    const arena = Arena.new();
    const first = arena.create(1);
    const name = arena.text("name");
    let last = arena.create(0 as u64);
    for (const i of 0..2000) { last = arena.create(i as u64); }
    const items = arena.copy(&[1, 2, 3]);
    *first += 1;
    assert(*first == 2 && *last == 1999 && name == "name" && items.length == 3, "values stay in place");
    assert(arena.capacity() > 16000, "capacity");
}

interface Shape {
    function area(self: &Self): f64;
    function grow(self: &mut Self, by: f64): void;
}

struct Square implements Shape {
    side: f64;
    log: Rc<Cell<i32>>;

    function area(self: &Square): f64 {
        return self.side * self.side;
    }

    function grow(self: &mut Square, by: f64): void {
        self.side += by;
    }

    function drop(self: &mut Square): void {
        self.log.get().update((count) => { *count += 1; });
    }
}

struct Dot implements Shape {
    function area(_self: &Dot): f64 {
        return 0.0;
    }

    function grow(_self: &mut Dot, _by: f64): void {}
}

test "owned dynamic values" {
    const dropped = Rc.new(Cell.new(0));
    {
        let shapes = Vector<Owned<dyn Shape>>.new();
        shapes.push(Owned.from(Square { side: 2.0, log: dropped.share() }));
        shapes.push(Owned.from(Dot {}));
        shapes.push(Owned.from(Square { side: 1.0, log: dropped.share() }));
        for (const shape of shapes.asMutSlice()) { shape.getMut().grow(1.0); }
        assert(shapes.iterate().map((shape) => shape.get().area()).reduce(0.0, (a, b) => a + b) == 13.0);
        drop(shapes.removeAt(0));
        assert(dropped.get().get() == 1);
    }
    assert(dropped.get().get() == 2);
}

test "arrays print, compare, and hash like slices" {
    const items = [1, 2, 3];
    assert(`${items}` == "[1, 2, 3]" && [[1, 2], [3, 4]].toString() == "[[1, 2], [3, 4]]");
    assert(items == [1, 2, 3]);
    let map = Map<[u8; 2], i32>.new();
    map.set([1, 2], 5);
    assert(*map.get(&([1, 2] as [u8; 2]))! == 5);
    const values = Vector<[i32; 2]>.from([[1, 2], [3, 4]]);
    assert(values.contains(&[3, 4]) && !values.contains(&[4, 3]));
}

test "vectors take the elements of others" {
    let all = Vector<String>.new();
    all.pushAll(Vector.from([String.from("a")]));
    all.pushAll(Vector.new());
    all.pushAll(Vector.from([String.from("b"), String.from("c")]));
    assert(all.join(",") == "a,b,c");
}

test "values that are inserted when they are missing" {
    let counts = Map<String, i32>.new();
    for (const word of ["a", "b", "a"]) { *counts.getOrSet(String.from(word), 0) += 1; }
    counts.remove("b");
    *counts.getOrSet(String.from("b"), 5) += 1;
    assert(counts.length == 2 && *counts.get("a")! == 2 && counts.set(String.from("b"), 0) == Some(6));
}

test "maps compare and print" {
    let map = Map<str, i32>.new();
    map.set("a", 1);
    map.set("b", 2);
    let other = Map<str, i32>.new();
    other.set("b", 2);
    assert(map != other && `${map} ${Map<i32, i32>.new()}` == "{a: 1, b: 2} {}");
    other.set("a", 1);
    assert(map == other);
    other.set("a", 3);
    assert(map != other);
}

test "loops over queues" {
    let queue = Deque<i32>.new();
    for (const i of 0..10) { queue.pushBack(i); }
    for (const _ of 0..8) { queue.popFront(); }
    queue.pushFront(7);
    let sum = 0;
    for (const item of &queue) { sum += *item; }
    assert(sum == 24 && `${queue}` == "[7, 8, 9]" && queue.iterate().map((item) => *item).collect() == [7, 8, 9]);
}

test "collections that give their elements away" {
    let map = Map<String, Vector<i32>>.new();
    for (const i of 0..20) { map.set(`${i}`, Vector.from([i])); }
    map.remove("3");
    let sum = 0;
    let keys = Vector<String>.new();
    for (const (key, value) of map.intoIterator()) {
        sum += value[0];
        keys.push(key);
    }
    assert(sum == 187 && keys.length == 19 && keys[3] == "4", "map");
    let half = Map<String, String>.new();
    for (const i of 0..5) { half.set(`${i}`, `value ${i}`); }
    // The rest is destroyed with the iterator.
    const (key, value) = half.intoIterator().next()!;
    assert(key == "0" && value == "value 0", "first");
    let set = Set<String>.new();
    for (const name of ["b", "a", "b"]) { set.add(name.toString()); }
    assert(set.intoIterator().collect().join(",") == "b,a", "set");
    let queue = Deque<String>.new();
    for (const i of 0..3) { queue.pushFront(`${i}`); }
    assert(queue.intoIterator().collect().join(",") == "2,1,0", "deque");
}

test "retain" {
    let words = Vector<String>.new();
    for (const word of ["a", "bb", "ccc", "dd"]) { words.push(String.from(*word)); }
    words.retain((word) => word.length == 2);
    assert(words == Vector.from([String.from("bb"), String.from("dd")]));
    words.retain((_) => false);
    assert(words.isEmpty());
    let ages = Map<String, i32>.new();
    for (const i of 0..100) { ages.set(`${i}`, i); }
    ages.retain((name, age) => {
        *age += 1;
        return name.length == 1;
    });
    assert(ages.length == 10 && ages.get("7") == &8 && ages.get("70") == null);
    for (const i of 0..100) { ages.set(`${i}`, i); }
    assert(ages.length == 100 && ages.get("70") == &70);
}

test "arrays copy and compare their elements" {
    const names = ["b".toString(), "a".toString()];
    let copy: [String; 2] = names.clone();
    copy[0].push("!");
    assert(names[0] == "b" && copy[0] == "b!" && copy[1] == "a");
    assert(names.equals(&["b".toString(), "a".toString()]));
    assert([1, 2] < [1, 3] && [2, 0] > [1, 9] && [1, 2].compare(&[1, 2]) == 0);
    let lists = Vector.from([Vector.from([2]), Vector.from([1, 2]), Vector.from([1])]);
    lists.sort();
    assert(`${lists}` == "[[1], [1, 2], [2]]");
}

test "literals adapt to the keys of a map" {
    let places = Map<(u8, i64), i32>.new();
    places.set((1, 2), 3);
    assert(places.get((1, 2)) == Some(&3) && places.has((1, 2)) && !places.has((2, 1)));
    let addresses = Map<[u8; 4], i32>.new();
    addresses.set([127, 0, 0, 1], 1);
    assert(addresses.get([127, 0, 0, 1]) == Some(&1));
}

struct Kept { ended: Rc<Cell<i32>>; function drop(self: &mut Kept): void { self.ended.get().update((count) => { *count += 1; }); } }

test "collections of given items" {
    assert(Map.from([("a", 1), ("b", 2), ("a", 3)]).get("a") == Some(&3));
    assert(Deque.from([1, 2, 3]).popFront() == Some(1));
    assert(Heap.from([1, 5, 3]).pop() == Some(5));
    const ended = Rc.new(Cell.new(0));
    let kept = Vector.of([Kept { ended: ended.share() }, Kept { ended: ended.share() }]);
    assert(kept.length == 2 && ended.get().get() == 0);
    kept.push(Kept { ended: ended.share() });
    drop(kept);
    assert(ended.get().get() == 3);
    const none: Vector<Kept> = Vector.of([]);
    assert(none.isEmpty());
    const pair = ("a".toString(), 1);
    assert(pair.clone() == pair);
}

function gathered<T extends Clone>(items: []T): Vector<T> { return Vector.from(items); }

test "wanted types reach the items" {
    const dropped = Rc.new(Cell.new(0));
    {
        const shapes: Vector<Owned<dyn Shape>> = Vector.of([Owned.from(Dot {}), Owned.from(Square { side: 2.0, log: dropped.share() })]);
        assert(shapes[0].get().area() == 0.0 && shapes[1].get().area() == 4.0);
    }
    assert(dropped.get().get() == 1);
    const edges: Map<str, Vector<(str, u32)>> = Map.from([("a", Vector.of([("b", 7), ("c", 2)])), ("c", Vector.of([]))]);
    assert(edges.at("a")[1].1 == 2 && edges.at("c").isEmpty());
    const large: Vector<u64> = gathered([1, 5000000000]);
    assert(large[1] == 5000000000);
    const maybe: Vector<u8> | null = gathered([1, 2]);
    assert(maybe!.length == 2);
}

test "repeated elements that follow each other can go" {
    let names = Vector.from(["b", "a", "b", "a", "a"].map((name) => name.toString()));
    names.dedup();
    assert(names.join("") == "baba");
    names.sort();
    names.dedup();
    assert(names.join("") == "ab");
    let numbers = Vector.from([1, 3, 2, 4, 6, 5]);
    numbers.dedupBy((left, right) => *left % 2 == *right % 2);
    assert(numbers == [1, 2, 5]);
    let none = Vector<i32>.new();
    none.dedup();
    assert(none.isEmpty());
}
