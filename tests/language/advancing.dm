// Iterators that give out some items and keep the rest, text that grows, and
// functions that read through references.
import { Lines } from "std/core/text";
import { assertEqual } from "std/testing";

struct Parser { lines: Lines; rows: Range<i32>; }

extend Parser {
    function head(self: &mut Parser): Vector<str> { return (&mut self.lines).takeWhile((line) => *line != "").collect(); }
    function rest(self: &Parser): usize { return self.lines.count(); }
    function area(self: &mut Parser): i32 { return self.rows.sum(); }
}

function two(items: &mut Lines): Vector<str> { return items.take(2).collect(); }

function sizes(items: &mut dyn Iterator<str>): usize { return items.take(2).map((item) => item.length).sum(); }

function first<I extends Iterator<T>, T>(items: I): T | null {
    let own = items;
    return own.next();
}

test "a reference to an iterator takes items out of it" {
    let lines = "a\nb\nc\nd\ne\nf".lines();
    assertEqual((&mut lines).take(2).count(), 2);
    assertEqual(lines.next(), "c");
    assertEqual(two(&mut lines), ["d", "e"]);
    assertEqual(first(&mut lines), "f");
    assert(lines.next() is None);
    let parser = Parser { lines: "k: v\nx\n\nbody\nend".lines(), rows: 0..4 };
    assertEqual(parser.head(), ["k: v", "x"]);
    assert(parser.rest() == 2 && parser.rest() == 2);
    assert(parser.area() == 6 && parser.area() == 6);
}

test "iterators behind dyn have all methods" {
    let lines = "one\nthree\nlast".lines();
    assertEqual(sizes(&mut lines), 8);
    assertEqual(lines.next(), "last");
}

test "iterators can be copied on purpose" {
    let lines = "a\nb\nc".lines();
    assert(lines.next() is Some(_));
    assertEqual(lines.clone().count(), 2);
    assertEqual(lines.count(), 2);
    const fixed = "a\nb".lines();
    assert(fixed.count() == 2 && fixed.count() == 2);
}

test "the next item if it fits" {
    let numbers = [1, 2, 7, 3].iterate().peekable();
    let small = Vector<i32>.new();
    while (numbers.nextIf((item) => **item < 5) is Some(item)) { small.push(*item); }
    assertEqual(small, [1, 2]);
    assertEqual(numbers.next(), 7);
    assertEqual(numbers.nextIf((item) => **item == 3), 3);
    assert(numbers.nextIf((_) => true) is None);
}

struct Page { title: String | null; id: i32 | null; body: String; }

function fresh(count: &mut i32): String {
    *count += 1;
    return `new`;
}

function shout(text: &mut String): void {
    text += "!";
    *text += `${1 + 1}`;
}

test "values for what is missing" {
    let made = 0;
    let page = Page { title: null, id: null, body: `` };
    page.title ??= fresh(&mut made);
    page.title ??= fresh(&mut made);
    page.id ??= 3;
    page.id ??= 4;
    assert(made == 1 && page.title == "new" && page.id == 3);
    let list: Vector<String | null> = Vector.of([null, `b`]);
    for (const i of 0..2) { list[i] ??= `x${i}`; }
    assertEqual(list, [Some(`x0`), Some(`b`)]);
}

test "text grows with +=" {
    let page = Page { title: `t`, id: null, body: `` };
    page.body += "abc";
    page.body += page.title!;
    page.body += `-${1}`;
    shout(&mut page.body);
    assertEqual(page.body, "abct-1!2");
    let texts = Vector.of([`a`, `b`]);
    for (const text of &mut texts) { text += "."; }
    texts[1] += texts[0].clone();
    assertEqual(texts, ["a.", "b.a."]);
    assert(["a.", "b.a."] == texts && texts != ["a."] && texts != ["a.", "b"] && texts == ["a.", "b.a."].toVector());
    assert(Vector<String>.new() == Vector<str>.new());
}

function tag(text: str): String { return `<${text}>`; }

function isBig(value: i32): bool { return value > 1; }

test "functions read through references" {
    const names = [`a`, `b`];
    assertEqual(names.iterate().map(tag).join(""), "<a><b>");
    assertEqual(["c"].iterate().map(tag).join(""), "<c>");
    assertEqual([1, 2, 3].iterate().filter(isBig).count(), 2);
    const change: (&str) => String = tag;
    assertEqual(change(&"d"), "<d>");
}

test "orders and pieces" {
    assertEqual([3, 1, 2].iterate().map((n) => *n * 10).sortedBy((a, b) => *b - *a), [30, 20, 10]);
    assertEqual(["pear", "fig", "apple"].iterate().sortedByKey((word) => word.length), ["fig", "pear", "apple"]);
    const isBreak = (c: u32): bool => c == ',' || c == 'ü';
    assertEqual("a,büc,".splitWhere(isBreak).collect(), ["a", "b", "c", ""]);
    assertEqual("".splitWhere(isBreak).collect(), [""]);
}
