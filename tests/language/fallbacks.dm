// `??` after methods that return references.
import { Map } from "std/map";

struct Point { x: i32; }
struct Person implements Clone { name: String; scores: Vector<i32>; }

test "plain values are copied" {
    const list = Vector.of([1, 2]);
    const none = Vector<i32>.new();
    assert((list.last() ?? 0) == 2 && (none.last() ?? 7) == 7);
    let counts = Map<String, usize>.new();
    for (const word of ["a", "b", "a"]) { counts.set(word.toString(), (counts.get(word) ?? 0) + 1); }
    assert((counts.get("a") ?? 0) == 2 && (counts.get("c") ?? 0) == 0);
    const words = ["x", "y"];
    assert((words.first() ?? "none") == "x");
    const copy: i32 = list.first() ?? list.length as i32;
    assert(copy == 1);
}

test "text and lists give a view" {
    const people = Map<u32, Person>.from([(1 as u32, Person { name: `Ada`, scores: Vector.of([3, 4]) })]);
    const names = Vector.of([`Ada`, `Max`]);
    const name = names.get(5) ?? "nobody";
    assert(name == "nobody" && (names.first() ?? "nobody") == "Ada");
    const nameOf = (id: u32): String => `${people.get(id).map((person) => &person.name) ?? "nobody"}`;
    assert(nameOf(1) == "Ada" && nameOf(2) == "nobody");
    const scores = people.get(2 as u32).map((person) => &person.scores) ?? [];
    assert(scores.length == 0);
    const lists = Map<u32, Vector<i32>>.from([(1 as u32, Vector.of([5, 6]))]);
    let sum = 0;
    for (const item of lists.get(1 as u32) ?? []) { sum += item; }
    for (const item of lists.get(2 as u32) ?? [100]) { sum += item; }
    assert(sum == 111);
}

test "references stay references" {
    const points = Vector.of([Point { x: 1 }]);
    const origin = Point { x: 0 };
    const point = points.get(3) ?? &origin;
    assert(point.x == 0 && (points.first() ?? &origin).x == 1);
    const find = (at: usize): i32 => {
        const found = points.get(at) ?? return -1;
        return found.x;
    };
    assert(find(0) == 1 && find(1) == -1);
    let list = Vector.of([1, 2]);
    let other = 5;
    const last = list.lastMut() ?? &mut other;
    *last += 1;
    assert(list == [1, 3]);
    // Several in a row.
    const none = Vector<i32>.new();
    assert((none.first() ?? none.last() ?? 9) == 9 && (none.first() ?? list.last() ?? 9) == 3);
}

struct User { name: String | null; tags: Vector<i32> | null; }

test "owned text and lists next to plain ones" {
    const load = (isThere: bool): String | null => isThere ? `abc` : null;
    const user = User { name: null, tags: null };
    const other = User { name: `Ada`, tags: Vector.of([1, 2]) };
    assert((user.name ?? "none") == "none" && (other.name ?? "none") == "Ada");
    assert((user.name ?? other.name ?? "none") == "Ada");
    assert((user.tags ?? []).length == 0 && (other.tags ?? []).length == 2);
    const text = load(true) ?? "";
    const missing = load(false) ?? "x";
    assert(text.length == 3 && missing == "x");
    // Where a String is needed, it stays one.
    const owned: String = load(false) ?? String.new();
    const again = load(false) ?? `y`;
    let list = Vector<String>.new();
    list.push(load(true) ?? `z`);
    list.push(again);
    assert(owned.isEmpty() && list.join(" ") == "abc y");
    let sum = 0;
    for (const i of 0..3) {
        const label = i == 1 ? `${i} item` : "items";
        sum += label.length;
        const kind = match (i) { 0 => "none", 1 => `one ${label}`, _ => `many` };
        sum += kind.length;
    }
    assert(sum == 5 + 4 + 6 + 10 + 5 + 4);
}

test "branches read references too" {
    const list = Vector.of([1, 2]);
    const names = Vector.of([`a`]);
    const isLong = list.length > 1;
    assert((isLong ? list.first()! : 0) == 1 && (isLong ? 3 : list.first()!) == 3);
    assert((isLong ? names.first()! : "x") == "a" && (!isLong ? names.first()! : "x") == "x");
    assert((if (isLong) { list.last()! } else { -1 }) == 2);
    const pick = (at: usize): i32 => match (at) { 0 => list.first()!, 1 => 10, _ => list.last()! };
    assert(pick(0) == 1 && pick(1) == 10 && pick(5) == 2);
    const chosen = match (list.length) { 2 => names.first()!, _ => "none" };
    assert(chosen == "a");
    const number = 5;
    const still = isLong ? list.first()! : &number;
    assert(*still == 1);
}
