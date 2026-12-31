import { BitSet } from "std/bitset";
import { Random } from "std/random";
import { SortedMap } from "std/sortedmap";
import { Uuid } from "std/uuid";

test "sorted map" {
    let map = SortedMap<String, i32>.new();
    assert(map.first() == null && map.popLast() == null);
    for (const (i, name) of "pear apple plum fig".split(" ").enumerate()) { map.set(name.toString(), i as i32); }
    assert(map.set(String.from("fig"), 9)! == 3 && map.length == 4);
    assert(map.iterate().map((entry) => entry.0.clone()).collect().join(" ") == "apple fig pear plum");
    assert(*map.get(&String.from("pear"))! == 0 && !map.has(&String.from("kiwi")));
    assert(map.from(&String.from("g")).map((entry) => entry.0.clone()).collect().join(" ") == "pear plum");
    assert(map.remove(&String.from("pear"))! == 0 && map.remove(&String.from("pear")) == null);
    const (name, value) = map.popFirst()!;
    assert(name == "apple" && value == 1 && *map.last()!.0 == "plum");
}

test "sorted map like a simple one" {
    let random = Random.seeded(3);
    let map = SortedMap<u64, u64>.new();
    let present = Vector<bool>.new();
    present.resize(3000, false);
    for (const round of 0..60000) {
        const key = random.below(3000);
        // First mostly grow, then mostly shrink.
        if (random.chance(round < 30000 ? 0.7 : 0.3)) {
            assert((map.set(key, key * 2) != null) == present[key]);
            present[key] = true;
        } else {
            assert(map.remove(&key).map((value) => value == key * 2) ?? false == present[key]);
            present[key] = false;
        }
    }
    const wanted = (0 as u64..3000).filter((key) => present[*key]).collect();
    assert(map.iterate().map((entry) => *entry.0).collect() == wanted && map.length == wanted.length);
    for (const start of [0 as u64, 1500, 2999]) {
        assert(map.from(start).count() == wanted.asSlice().filter((key) => *key >= *start).length);
    }
}

test "sorted map that gives its entries away" {
    let map = SortedMap<i32, String>.new();
    for (const i of 0..500) { map.set((i * 7) % 500, `${i}`); }
    let next = 0;
    for (const (key, value) of map.intoIterator()) {
        assert(key == next && value.parseI32()! * 7 % 500 == key);
        next += 1;
    }
    assert(next == 500);
}

test "bit set" {
    let set = BitSet.new();
    assert(set.isEmpty() && set.add(3) && set.add(200) && !set.add(3) && set.add(64));
    assert(set.iterate().collect() == [3, 64, 200] && set.count() == 3 && !set.has(1000));
    let other = BitSet.new();
    other.add(64);
    other.add(65);
    let both = set.clone();
    both.keepAll(&other);
    assert(both.iterate().collect() == [64]);
    both.addAll(&other);
    assert(both == other);
    set.removeAll(&other);
    assert(set.remove(200) && !set.remove(200) && set.iterate().collect() == [3] && BitSet.new().iterate().count() == 0);
}

test "uuid" {
    const id = Uuid.random()!;
    assert(id.version() == 4 && Uuid.parse(&id.toString())! == id && id != Uuid.random()!);
    assert(Uuid.timed()!.version() == 7);
    assert(Uuid.parse("F81D4FAE-7DEC-11D0-A765-00A0C91E6BF6")!.toString() == "f81d4fae-7dec-11d0-a765-00a0c91e6bf6");
    assert(Uuid.parse("f81d4fae7dec-11d0-a765-00a0c91e6bf6-") == null && Uuid.parse("ä1d4fae-7dec-11d0-a765-00a0c91e6bf6") == null);
}

test "sorted maps count, and run backward" {
    let counts = SortedMap<i32, i32>.new();
    // Many keys in mixed order split blocks in the middle.
    for (const i of 0..2000) { *counts.getOrSet(i * 7 % 1000, 0) += i; }
    assert(counts.length == 1000 && counts.values().every((n) => *n >= 1000));
    for (const (i, key) of counts.keys().enumerate()) { assert(*key == i as i32 && counts[key] == *counts.get(key)!); }
    const back = counts.iterate().reverse().map((entry) => *entry.0).collect();
    assert(back == (0..1000).reverse().collect());
    const some = counts.from(&990).reverse().map((entry) => *entry.0).collect();
    assert(some == (990..1000).reverse().collect());
    assert(counts.from(&5000).reverse().next().isNone() && SortedMap<i32, i32>.new().iterate().reverse().next().isNone());
}

test "keys of other types that compare" {
    let ages = SortedMap<String, i32>.new();
    for (const (name, age) of [("eve", 3), ("adam", 1), ("bob", 2)]) { ages.set(name.toString(), *age); }
    assert(ages.get("bob") == Some(&2) && ages["eve"] == 3 && !ages.has("carol") && ages.has(&"adam".toString()));
    ages["adam"] += 5;
    assert(ages.remove("adam") == 6 && ages.length == 2);
    assert(ages.from("c").next()!.0 == "eve");
    let bytes = SortedMap<u8, i32>.new();
    bytes[7] = 1;
    assert(bytes.get(7) == bytes.get(&7) && bytes[7] == 1 && bytes[&7] == 1 && !bytes.has(255));
    let places = SortedMap<(u8, u8), i32>.new();
    places[(1, 2)] = 3;
    assert(places.get((1, 2)) == Some(&3) && places.get(&(1, 2)) == Some(&3) && places.get((1, 3)) == null);
}
