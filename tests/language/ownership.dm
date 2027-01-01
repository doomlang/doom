// Destruction order, moves, and borrowing.
import { Cell } from "std/box";
import { replace, swap } from "std/memory";
import { Mutex } from "std/sync";

struct Noisy {
    name: str;
    log: *mut String;

    function drop(self: &mut Noisy): void {
        unsafe { (&mut *self.log).push(self.name); }
    }
}

function noisy(name: str, log: &mut String): Noisy {
    return Noisy { name: name, log: log as *mut String };
}

function consume(value: Noisy): void {
    unsafe { (&mut *value.log).push("<"); }
}

test "values are destroyed in reverse order" {
    let log = String.new();
    {
        const _a = noisy("a", &mut log);
        const _b = noisy("b", &mut log);
    }
    assert(log == "ba", log.asStr());
}

test "moved values are destroyed by their new owner" {
    let log = String.new();
    {
        const a = noisy("a", &mut log);
        const _b = noisy("b", &mut log);
        consume(a);
        const _c = noisy("c", &mut log);
    }
    assert(log == "<acb", log.asStr());
}

test "conditional moves" {
    for (const take of [true, false]) {
        let log = String.new();
        {
            const a = noisy("a", &mut log);
            if (*take) { consume(a); }
        }
        assert(log == (*take ? "<a" : "a"), log.asStr());
    }
}

test "partial moves" {
    let log = String.new();
    {
        const pair = (noisy("a", &mut log), noisy("b", &mut log));
        consume(pair.1);
    }
    assert(log == "<ba", log.asStr());
}

test "assignment destroys the old value" {
    let log = String.new();
    {
        let value = noisy("a", &mut log);
        value = noisy("b", &mut log);
        assert(value.name == "b", "new value");
    }
    assert(log == "ab", log.asStr());
}

test "containers destroy their elements" {
    let log = String.new();
    {
        let items = Vector<Noisy>.new();
        items.push(noisy("a", &mut log));
        items.push(noisy("b", &mut log));
        items.push(noisy("c", &mut log));
        const _ = items.pop();
        const _kept = items.removeAt(0);
    }
    assert(log == "cab", log.asStr());
}

test "matching moves payloads" {
    let log = String.new();
    {
        const maybe: Noisy | null = noisy("a", &mut log);
        match (maybe) {
            Some(value) => { consume(value); },
            None => {},
        }
    }
    assert(log == "<a", log.asStr());
}

test "early returns run destructors" {
    let log = String.new();
    const run = (stop: bool, target: &mut String): i32 => {
        const _a = noisy("a", target);
        if (stop) { return 1; }
        const _b = noisy("b", target);
        return 2;
    };
    assert(run(true, &mut log) == 1 && run(false, &mut log) == 2, "results");
    assert(log == "aba", log.asStr());
}

test "references" {
    let a = String.from("a");
    let b = String.from("b");
    swap(&mut a, &mut b);
    const old = replace(&mut a, String.from("c"));
    assert(a == "c" && b == "a" && old == "b", "swap and replace");
    let numbers = Vector.from([1, 2, 3]);
    for (const number of &mut numbers) { *number *= 2; }
    assert(numbers == Vector.from([2, 4, 6]), "mutable iteration");
}

test "variables that get their value later" {
    let log = String.new();
    for (const early of [true, false]) {
        let number: i32;
        let value: Noisy;
        if (*early) {
            number = 1;
            value = noisy("a", &mut log);
        } else {
            number = 2;
            value = noisy("b", &mut log);
        }
        assert(number == (*early ? 1 : 2) && value.name == (*early ? "a" : "b"));
        let unused: Noisy;
        if (number == 2) { unused = noisy("c", &mut log); }
        value = noisy("d", &mut log);
    }
    assert(log == "adbcd" || log == "adbdc", log.asStr());
    let table: [u32; 4];
    table = [7; 4];
    table[1] = 3;
    assert(table == [7, 3, 7, 7]);
}

test "several variables change together" {
    let (a, b) = (1, 2);
    (a, b) = (b, a + b);
    assert(a == 2 && b == 3);
    let words = Vector.from([String.from("x"), String.from("y")]);
    let last = String.from("z");
    let pair = (0, 0.0);
    (words[0], last, pair.1) = (last, replace(&mut words[1], String.from("w")), 2.5);
    assert(words.asSlice().join("") == "zw" && last == "y" && pair.1 == 2.5);
    const swapped = comptime {
        let (x, y) = (1, 2);
        let z: i32;
        z = 10;
        (x, y) = (y, x);
        x * z + y
    };
    assert(swapped == 21);
}

struct Counter { value: i32; seen: Vector<i32>; }

extend Counter {
    function note(self: &mut Counter, value: i32): i32 {
        self.value += value;
        return self.value;
    }
}

test "an index can use the container that it changes" {
    let items = [1, 2, 3].toVector();
    items[items.length - 1] = 9;
    items[items[0] as usize] += 5;
    let table = [items.clone(), items.clone()].toVector();
    table[table.length - 1].push(4);
    table[0][1] = 8;
    items[items.length - 2..items.length].fill(0);
    assert(items.asSlice() == [1, 0, 0]);
    assert(table[1].asSlice() == [1, 7, 9, 4] && table[0].asSlice() == [1, 8, 9]);
}

test "arguments without references do not extend a borrow" {
    let counter = Counter { value: 1, seen: [1, 2].toVector() };
    const first = counter.note(2);
    const second = counter.note(first);
    counter.seen.push(second);
    assert(counter.value == 6 && counter.seen.asSlice() == [1, 2, 6]);
}

enum Level { Low, High(name: String) }

function levelOf(items: []Level, index: usize): &Level {
    return items.get(index) ?? &Level.Low;
}

function always(): &Level { return &Level.Low; }

test "references to plain enum cases last forever" {
    const items = [Level.High(String.from("top"))];
    assert(match (levelOf(&items, 0)) { High(name) => name == "top", Low => false });
    assert(match (levelOf(&items, 1)) { High(_) => false, Low => true });
    assert(match (always()) { High(_) => false, Low => true });
}

function describe<T extends Display>(value: &T): String { return `<${value}>`; }
function same<T extends Equal>(left: &T, right: &T): bool { return left == right; }

test "generic functions borrow their arguments" {
    const list = Vector.from([1, 2]);
    const text = String.from("a");
    assert(describe(list) == "<[1, 2]>" && describe(&list) == describe(list) && describe(text) == describe("a"));
    assert(describe(1 + 2) == "<3>" && describe(list[1]) == "<2>" && describe(String.from("b")) == "<b>");
    assert(same(list, list.clone()) && same(&text, text) && same(3 as u8, 3));
    const view: &dyn Display = &list;
    assert(describe(view) == "<[1, 2]>" && `${view}` == "[1, 2]");
}

struct Part { bytes: []u8; }

// The bytes belong to `all` and not to the containers they went through.
function throughContainers(all: []u8): Vector<Part> {
    let items = Map<String, Part>.new();
    items.set(String.from("a"), Part { bytes: all[..1] });
    let out = Vector<Part>.new();
    for (const item of items.values()) { out.push(Part { bytes: item.bytes }); }
    for (const (_, item) of &items) { out.push(Part { bytes: item.bytes }); }
    const list = Vector.from([all[1..]]);
    for (const part of list.iterate()) { out.push(Part { bytes: *part }); }
    return out;
}

test "references that come out of a container outlive it" {
    const parts = throughContainers("abc".bytes());
    assert(parts.length == 3 && parts[0].bytes == "a".bytes() && parts[2].bytes == "bc".bytes());
}

function countUps(text: str): usize {
    const steps = Vector<str>.from([text, ".."]);
    const kept = steps.iterate().filter((part) => **part != ".").collect();
    return kept.iterate().takeWhile((part) => ***part == "..").count() + steps.iterate().map((part) => part.length).sum();
}

test "iterators over values from a parameter" {
    assert(countUps("..") == 6 && countUps("a") == 3);
}

struct Named {
    id: i32;
    name: String;
}

function visit<R>(named: &Mutex<Named>, use: (&mut Named) => R): R { return named.with(use); }

test "functions that see the value of a lock" {
    const named = Mutex.new(Named { id: 1, name: String.from("n") });
    const outer = String.from("outer");
    assert(named.with((own) => own.id > 0 ? "yes" : "no") == "yes");
    assert(named.with((_) => outer.asStr()) == "outer");
    assert(visit(&named, (own) => own.name.clone()) == "n");
    assert(visit(&named, (own) => own.id == 1 ? "one" : "many") == "one");
    const text = Cell<str>.new("text");
    assert(text.update((own) => *own) == "text");
}

test "locks keep references that live long enough" {
    const text = String.from("a b");
    const words = Mutex.new(Vector<str>.new());
    for (const word of text.split(" ")) { words.lock().getMut().push(word); }
    {
        let guard = words.lock();
        const first = guard.get()[0];
        guard.getMut().push(first);
    }
    assert(*words.lock().get() == ["a", "b", "a"]);
}

function lookedUp(key: str): str {
    let names = Map<str, (u32, str)>.new();
    names.set(key, (1, key));
    return names.get(key)!.1;
}

function firstOf(text: str): str {
    let words = Vector<str>.new();
    words.push(text);
    const pair = (&words, 1);
    const first = *pair.0.get(0)!;
    // The list does not lend the text.
    words.clear();
    return first;
}

test "text that a collection refers to outlives the collection" {
    const text = String.from("a b");
    assert(lookedUp(&text) == "a b" && firstOf(&text) == "a b");
}

struct Shelf { books: Vector<i32>; }

function count(shelf: &Shelf): i32 { return shelf.books.length as i32; }

function both(left: &Shelf, right: &Shelf): i32 { return count(left) + count(right); }

function top(shelf: &Shelf): &i32 { return &shelf.books[0]; }

function stock(shelf: &mut Shelf): i32 {
    let total = both(shelf, shelf);
    for (const book of &shelf.books) { total += count(shelf) * *book; }
    const first = top(shelf);
    total += *first + count(shelf);
    shelf.books.push(total);
    return total;
}

function joined(left: []i32, right: []i32): i32 { return left[0] * 10 + right[right.length - 1]; }

function rest(items: []i32): []i32 { return items[1..]; }

function update(items: []mut i32): void {
    const last = joined(items, rest(items));
    items[0] = last;
}

test "readers of something that can change" {
    let shelf = Shelf { books: Vector.from([3, 4]) };
    assert(stock(&mut shelf) == 4 + 14 + 5 && shelf.books.length == 3);
    let items = [1, 2, 3];
    update(&mut items);
    assert(items == [13, 2, 3]);
}
