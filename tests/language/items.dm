// Items of maps in brackets, and defaults for type parameters.
import { Deque } from "std/deque";
import { Map } from "std/map";
import { Set } from "std/set";
import { SortedMap } from "std/sortedmap";

test "reads and changes the items of a map" {
    let ages = Map<String, i32>.new();
    ages["Anna".toString()] = 30;
    ages["Bob".toString()] = 40;
    ages["Anna".toString()] = 31;
    ages["Bob"] += 1;
    ages["Bob"]++;
    assert(ages["Anna"] == 31 && ages["Bob"] == 42 && ages.length == 2);
    // The value can use the map.
    ages["Cleo".toString()] = ages.length as i32 + ages["Bob"];
    assert(ages["Cleo"] == 44);
    let names = Map<u8, Vector<String>>.new();
    names[1] = Vector.new();
    names[1].push("a".toString());
    names[1][0] = "b".toString();
    assert(names[1][0] == "b" && names[1].length == 1);
    const change = (map: &mut Map<u8, Vector<String>>): void => { map[2] = Vector.new(); };
    change(&mut names);
    assert(names.length == 2);
    let sorted = SortedMap<i32, String>.new();
    sorted[3] = "c".toString();
    sorted[&3].push("!");
    assert(sorted[&3] == "c!");
}

struct Holder { maps: Vector<Map<i64, f64>>; }

test "finds plain numbers as keys" {
    let holder = Holder { maps: Vector.new() };
    holder.maps.push(Map.new());
    holder.maps[0][5] = 1;
    holder.maps[0][-6] = 2.5;
    const map = &holder.maps[0];
    assert(map.get(5) == Some(&1.0) && map[-6] == 2.5 && map.has(5) && !map.has(7));
    let set = Set<u64>.new();
    set.add(9);
    assert(set.has(9) && set.remove(9) && !set.has(9));
}

struct Counter<T, N = u64> {
    item: T;
    count: N;
}

struct Buffer<T = u8> {
    items: Vector<T>;

    function new(): Buffer<T> { return Buffer<T> { items: Vector.new() }; }
}

type Answer<T, E = String> = Result<T, E>;

function zero<T extends Integer = i64>(): T { return 0 as T; }

function half(text: str): Answer<u64> {
    const number = text.parseU64();
    return number == null ? Err(`'${text}' is not a number`) : Ok(number / 2);
}

function count(counter: &Counter<str>): u64 { return counter.count; }

test "uses defaults of type parameters" {
    const counter: Counter<str> = Counter { item: "a", count: 3 };
    assert(count(&counter) == 3);
    const small = Counter<str, u8> { item: "a", count: 3 };
    assert(small.count == 3 as u8);
    let bytes = Buffer.new();
    bytes.items.push(255);
    const same: Buffer = bytes;
    assert(same.items[0] == 255 as u8);
    let words = Buffer<String>.new();
    words.items.push("a".toString());
    assert(words.items.length == 1);
    assert(zero() == 0 as i64 && zero<u8>() == 0 as u8);
    assert(half("8")! == 4 && half("x").isErr());
}

test "changes the items of containers that are no slices" {
    let queue = Deque<i32>.new();
    queue.pushBack(1);
    queue.pushFront(2);
    queue[0] = 5;
    queue[1] += 1;
    queue[queue.length - 1] *= 3;
    assert(queue[0] == 5 && queue[1] == 6);
}
