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
