import { Set } from "std/set";
import { Deque } from "std/deque";
import { Heap, Reverse } from "std/heap";
import { Box, Cell, Rc, Weak } from "std/box";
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
    assert(!a.add(2) && a.has(2) && a.size() == 3, "add");
    assert(a.union(&b).size() == 4 && a.intersection(&b) == Set.from([3, 2]), "algebra");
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
