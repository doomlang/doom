struct Counter implements Iterator<i32> {
    left: i32;

    function next(self: &mut Counter): i32 | null {
        if (self.left == 0) { return null; }
        self.left -= 1;
        return self.left;
    }
}

function down(from: i32): Counter {
    return Counter { left: from };
}

test "adapters" {
    const factor = 3;
    assert(down(4).map((x) => x * factor).collect() == [9, 6, 3, 0]);
    assert(down(6).filter((x) => *x % 2 == 0).map((x) => `<${x}>`).collect().asSlice().join("") == "<4><2><0>");
    assert(down(9).skip(2).take(3).collect() == [6, 5, 4]);
    assert(down(2).skip(5).collect().isEmpty());
    assert(down(2).chain(down(3)).collect() == [1, 0, 2, 1, 0]);
    for (const (index, item) of down(5).enumerate()) { assert(index as i32 + item == 4); }
    const pairs = down(3).zip(["a", "b", "c", "d"].iterate()).map((pair) => `${pair.0}${pair.1}`).collect();
    assert(pairs.asSlice().join(" ") == "2a 1b 0c");
}

test "results" {
    assert(down(5).count() == 5);
    assert(down(5).reduce(0, (sum, x) => sum + x) == 10);
    assert(down(5).some((x) => x == 3) && !down(5).every((x) => x > 0));
    let source = down(5);
    assert(source.find((x) => *x < 3) == 2);
    assert(source.next() == 1);
    assert(down(3).sorted() == [0, 1, 2]);
    let total = 0;
    down(4).forEach((x) => { total += x; });
    assert(total == 6);
}

test "slices, text, and maps" {
    const words = Vector.from([String.from("one"), String.from("three"), String.from("five")]);
    const lengths = words.iterate().map((word) => word.length).collect();
    assert(lengths == [3, 5, 4]);
    assert("a,b,,c".split(",").filter((part) => !part.isEmpty()).collect() == ["a", "b", "c"]);
    let ages = Map<str, i32>.new();
    ages.set("x", 1);
    ages.set("y", 2);
    assert(ages.values().map((age) => *age).reduce(0, (a, b) => a + b) == 3);
    assert(ages.iterate().filter((entry) => *entry.1 > 1).count() == 1);
}

function sum(items: &mut dyn Iterator<i32>): i32 {
    let total = 0;
    while (true) {
        const item = items.next();
        if (item == null) { return total; }
        total += item;
    }
}

test "dynamic iterators" {
    let counter = down(4);
    assert(sum(&mut counter) == 6);
}

function total(numbers: Range<u8>): i32 {
    let sum = 0;
    for (const number of numbers) { sum += number as i32; }
    return sum;
}

test "ranges" {
    assert((1..4).map((n) => n * n).collect() == [1, 4, 9]);
    assert((1..=3).collect() == [1, 2, 3] && (3..3).collect().isEmpty() && (3..=2).collect().isEmpty());
    assert(total(250..=255) == 1515 && total(0..=0) == 0 && total(9..3) == 0);
    assert((0..4).reverse().collect() == [3, 2, 1, 0] && (0..=3).reverse().collect() == [3, 2, 1, 0]);
    const lowest: Range<i8> = -128..=-126;
    assert(lowest.reverse().collect() == [-126, -127, -128]);
    assert((0..0).reverse().next() == null && (5..=5).reverse().collect() == [5]);
    const page = 10..=20;
    assert(page.has(20) && page.has(10) && !page.has(21) && !(10..20).has(20) && `${page} ${0..3}` == "10..=20 0..3");
    let steps = Vector<usize>.new();
    for (const i of (0..words().length).reverse()) { steps.push(i); }
    assert(steps == [2, 1, 0]);
    const fixed = comptime { (1..=10).reduce(0, (sum, n) => sum + n) };
    assert(fixed == 55);
}

function words(): Vector<str> {
    return Vector.from(["a", "b", "c"]);
}

test "steps and ends" {
    assert((0..10).stepBy(4).collect() == [0, 4, 8] && (0..3).stepBy(1).count() == 3 && (0..2).stepBy(9).collect() == [0]);
    assert(down(6).takeWhile((n) => *n > 3).collect() == [5, 4]);
    assert(down(6).last() == 0 && down(0).last() == null);
}

test "searching and adding up slices" {
    const numbers = [4, 1, 5, 1, 9];
    assert(numbers.find((n) => *n > 4).map((n) => *n) == 5 && numbers.findIndex((n) => *n == 7) == null);
    assert(*numbers.min()! == 1 && *numbers.max()! == 9 && numbers.sum() == 20);
    const none: []f64 = [];
    assert(none.sum() == 0.0 && none.max() == null);
    assert(numbers.startsWith([4, 1]) && numbers.endsWith([9]) && !numbers.endsWith([4, 1, 5, 1, 9, 9]));
    assert(numbers.chunks(2).map((part) => part.length).collect() == [2, 2, 1]);
    assert(numbers.windows(4).map((part) => part.sum()).collect() == [11, 16]);
    assert(numbers.windows(6).next() == null);
    let words = Vector.from(["ccc", "a", "bb"]);
    words.sortByKey((word) => word.length);
    assert(words.asSlice() == ["a", "bb", "ccc"]);
}

test "searching and adding up iterators" {
    assert((1..5).sum() == 10 && (1..5).map((n) => n as f64 / 2.0).sum() == 5.0);
    assert([3, 1, 2].iterate().map((n) => *n).min() == 1 && (0..0).max() == null);
    assert((5..9).findIndex((n) => n == 7) == 2);
    assert((1..4).flatMap((n) => 0..n).collect() == [0, 0, 1, 0, 1, 2]);
}

test "pieces of text" {
    assert("a=b=c".splitOnce("=") == Some(("a", "b=c")) && "abc".splitOnce("=") == null);
    assert("  one two\n three ".words().collect() == ["one", "two", "three"]);
    assert("Content-Type".equalsIgnoreCase("content-type") && !"a".equalsIgnoreCase("b"));
}

test "tuples" {
    assert((1, "a") == (1, "a") && (1, "a") != (1, "b"));
    assert((1, 2, 3).compare(&(1, 3, 0)) < 0 && `${(1, "x", true)}` == "(1, x, true)");
    let seen = Map<(i32, i32), str>.new();
    seen.set((1, 2), "found");
    assert(seen.get(&(1, 2)).map((text) => *text) == "found" && seen.get(&(2, 1)) == null);
    let pairs = Vector.from([(2, "b"), (1, "z"), (2, "a")]);
    pairs.sort();
    assert(pairs.asSlice() == [(1, "z"), (2, "a"), (2, "b")]);
}

test "options and results continue" {
    const half = (n: i32): i32 | null => n % 2 == 0 ? Some(n / 2) : null;
    assert(Some(8).andThen(half).andThen(half) == 2 && Some(3).andThen(half) == null);
    assert(Some(3).filter((n) => *n > 2) == 3 && Some(1).filter((n) => *n > 2) == null);
    const small = (n: i32): Result<i32, str> => n < 10 ? Ok(n * 3) : Err("large");
    assert(small(2).andThen(small).ok() == 18 && small(5).andThen(small).err() == "large");
}

test "more ways to change iterators" {
    const words = ["1", "x", "3"];
    assert(words.iterate().filterMap((word) => word.parseI32()).collect() == [1, 3].toVector());
    assert((0..6).skipWhile((n) => *n != 3).collect() == [3, 4, 5].toVector());
    assert((0..3).skipWhile((_) => true).count() == 0);
    const (even, odd) = (0..5).partition((n) => *n % 2 == 0);
    assert(even == [0, 2, 4].toVector() && odd == [1, 3].toVector());
    assert((1..=5).product() == 120 && (0..0).product() == 1);
    assert((-3..3).minBy((a, b) => (a * a).compare(&(b * b))) == 0);
    assert((0..0).minBy((a, b) => a.compare(b)) == null);
    // Items that are missing values themselves.
    const holes: [i32 | null; 3] = [1, null, 3];
    assert(holes.iterate().map((item) => *item).partition((item) => item.isSome()).1.length == 1);
}

test "looking at the next item" {
    let items = "12+3".chars().peekable();
    let number: u32 = 0;
    while (items.peek().map((char) => *char >= '0' && *char <= '9') ?? false) { number = number * 10 + items.next()! - '0'; }
    assert(number == 12);
    assert(*items.peek()! == '+' && *items.peek()! == '+');
    assert(items.collect().length == 2);
    let none = (0..0).peekable();
    assert(none.peek() == null && none.next() == null && none.peek() == null);
}

test "items from the last to the first" {
    const words = ["a", "b", "c"].toVector();
    assert(words.iterate().reverse().map((word) => *word).collect().join("") == "cba");
    assert(words[1..].iterate().reverse().count() == 2 && words[..0].iterate().reverse().next() == null);
    assert(["bb", "a", "cc"].iterate().maxBy((a, b) => a.length.compare(&b.length)) == Some(&"bb"));
}

test "copies of what references point to" {
    const words = ["bb".toString(), "a".toString()];
    const first: String | null = words.first().cloned();
    assert(first == Some("bb".toString()));
    assert(words[..0].first().cloned() == null);
    const short: Vector<String> = words.iterate().filter((word) => word.length == 1).cloned().collect();
    assert(short.join("") == "a");
    assert([1, 2, 3].iterate().cloned().sum() == 6);
}

test "collecting results and maps" {
    const numbers = (text: str): Result<Vector<i64>, String> => text.split(" ").map((word) => word.parseI64().okOr(`bad ${word}`)).collectResults();
    assert(`${numbers("1 2 3")}` == "Ok([1, 2, 3])");
    assert(`${numbers("1 x y")}` == "Err(bad x)" && `${numbers("4")}` == "Ok([4])");
    // Nothing is taken after the first error.
    let taken = 0;
    const first: Result<Vector<i32>, i32> = (0..5).map((n): Result<i32, i32> => { taken += 1; return n == 2 ? Err(n) : Ok(n); }).collectResults();
    assert(first.err() == Some(2) && taken == 3);
    const ages = [("eve", 3), ("bob", 4), ("eve", 5)].iterate().cloned().collectMap();
    assert(ages.length == 2 && ages.get("eve") == Some(&5));
    assert(["a", "b"].iterate().map((word) => (word.toString(), word.length)).collectMap()["b"] == 1);
}

test "sums of values and of references" {
    assert([1.5, 2.5].iterate().sum() == 4.0 && [2, 3, 4].iterate().filter((x) => **x > 2).product() == 12);
    assert(down(4).sum() == 6 && (1..=5).product() == 120);
    assert(Vector<u8>.new().iterate().sum() == 0 && ["a", "bc"].iterate().map((x) => x.length).sum() == 3);
}

test "change items through an iterator" {
    let numbers = Vector.of([1, 2, 3, 4]);
    *numbers.iterateMut().find((number) => **number == 3)! = 30;
    for (const number of numbers.iterateMut().filter((number) => **number % 2 == 0)) { *number += 1; }
    assert(numbers.asSlice() == [1, 3, 31, 5]);
    let empty: [i32; 0] = [];
    assert(empty.iterateMut().next() == null);
    *numbers.lastMut()! = 6;
    *numbers.firstMut()! += 1;
    *numbers.getMut(1)! = 4;
    assert(numbers.asSlice() == [2, 4, 31, 6] && numbers.getMut(4) == null && empty.lastMut() == null);
}

test "groups by a key" {
    const words = ["apple", "bean", "avocado", "corn", "beet"];
    const groups = words.iterate().groupBy((word) => word.bytes()[0]);
    assert(groups.length == 3 && groups['a'].length == 2 && *groups['b'][1] == "beet");
}

test "join the items of an iterator" {
    assert([1, 2, 3].iterate().map((number) => *number * 2).join(", ") == "2, 4, 6");
    assert(Vector<str>.new().iterate().join(", ").isEmpty() && ["a"].iterate().join(", ") == "a");
}

test "the item with the smallest or largest key" {
    const words = ["three", "on", "seven"];
    assert(words.minByKey((word) => word.length) == &"on");
    assert(words.maxByKey((word) => word.length) == &"three");
    assert(words.maxBy((left, right) => left.compare(right)) == &"three");
    assert(down(5).minByKey((x) => (*x - 2).abs()) == 2);
    assert(down(5).maxByKey((x) => (*x - 1).abs()) == 4);
}
