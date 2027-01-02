// Code that is easy to get wrong when a compiler makes it faster.
import { volatileRead } from "std/core/intrinsics";

function hide<T>(value: T): T {
    let values = Vector.of([value]);
    return values.pop()!;
}

test "the smallest number becomes a float" {
    const least: i64 = -9223372036854775808;
    assert(least as f64 == -9223372036854775808.0);
    assert(hide(least) as f64 == least as f64);
}

test "comparisons next to the limits of a type" {
    let count = 0;
    for (const value of [0 as u64, 1, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF]) {
        if (*value > 0xFFFFFFFFFFFFFFFE) { count += 1; }
        if (*value <= 0xFFFFFFFFFFFFFFFF) { count += 10; }
        if (*value < 1) { count += 100; }
    }
    assert(count == 141);
}

enum Kind { Word, Number, End }

struct Names { numbers: Map<u32, Kind>; words: Vector<String>; }

function kindOf(names: &Names, symbol: u32): Kind {
    const kind = names.numbers.get(&symbol);
    return kind == null ? Kind.End : *kind!;
}

test "a choice behind a branch" {
    let names = Names { numbers: Map.new(), words: Vector.new() };
    for (const n of 0..20 as u32) { names.numbers.set(n * 3, n % 2 == 0 ? Kind.Word : Kind.Number); }
    let text = String.new();
    for (const n of 0..12 as u32) {
        text.push(match (kindOf(&names, n)) { Word => "w", Number => "n", End => "-" });
    }
    assert(text == "w--n--w--n--");
}

// Flip the front of a list until the first number is 1.
function flips(start: []i32): i32 {
    let list = Vector.from(start);
    let count = 0;
    while (list[0] != 1) {
        let (low, high) = (0 as usize, list[0] as usize - 1);
        while (low < high) {
            const other = list[low];
            list[low] = list[high];
            list[high] = other;
            low += 1;
            high -= 1;
        }
        count += 1;
    }
    return count;
}

test "loops that change what they test" {
    assert(flips([1, 2, 3]) == 0);
    assert(flips([3, 1, 2]) == 2);
    assert(flips([3, 1, 4, 5, 2]) == 7);
}

test "shifts by constants" {
    const value = hide(0x123456789ABCDEF0 as u64);
    assert(value << 60 == 0);
    assert(value >> 60 == 1);
    assert((value & 0xFFFF) as u32 << 16 == 0xDEF00000);
}

test "a volatile read sees the value of a variable" {
    const seen = (value: i64): i64 => unsafe { volatileRead(&value as *const i64) };
    assert(seen(7) == 7 && seen(-3) == -3);
}

// Texts of every length that is compared without a call, and some longer ones.
function isWritten(text: str, length: usize): bool {
    return match (length) {
        0 => text == "",
        1 => text == "a",
        2 => text == "ab",
        3 => text == "abc",
        4 => text == "abcd",
        5 => text == "abcde",
        6 => text == "abcdef",
        7 => text == "abcdefg",
        8 => text == "abcdefgh",
        9 => text == "abcdefghi",
        10 => text == "abcdefghij",
        11 => text == "abcdefghijk",
        12 => text == "abcdefghijkl",
        13 => text == "abcdefghijklm",
        14 => text == "abcdefghijklmn",
        15 => text == "abcdefghijklmno",
        16 => text == "abcdefghijklmnop",
        17 => text == "abcdefghijklmnopq",
        18 => text == "abcdefghijklmnopqr",
        19 => text == "abcdefghijklmnopqrs",
        20 => text == "abcdefghijklmnopqrst",
        21 => text == "abcdefghijklmnopqrstu",
        22 => text == "abcdefghijklmnopqrstuv",
        23 => text == "abcdefghijklmnopqrstuvw",
        24 => text == "abcdefghijklmnopqrstuvwx",
        25 => text == "abcdefghijklmnopqrstuvwxy",
        26 => text == "abcdefghijklmnopqrstuvwxyz",
        27 => text == "abcdefghijklmnopqrstuvwxyz0",
        28 => text == "abcdefghijklmnopqrstuvwxyz01",
        29 => text == "abcdefghijklmnopqrstuvwxyz012",
        30 => text == "abcdefghijklmnopqrstuvwxyz0123",
        31 => text == "abcdefghijklmnopqrstuvwxyz01234",
        32 => text == "abcdefghijklmnopqrstuvwxyz012345",
        33 => text == "abcdefghijklmnopqrstuvwxyz0123456",
        34 => text == "abcdefghijklmnopqrstuvwxyz01234567",
        _ => false,
    };
}

test "texts of the program are compared completely" {
    const letters = hide("abcdefghijklmnopqrstuvwxyz0123456789");
    for (const length of 0..35 as usize) {
        assert(isWritten(letters[..length], length));
        assert(!isWritten(letters[..length + 1], length));
        if (length > 0) { assert(!isWritten(letters[1..length + 1], length)); }
        // One other letter anywhere makes a difference.
        for (const at of 0..length) {
            const changed = `${letters[..at]}#${letters[at + 1..length]}`;
            assert(!isWritten(changed, length) && changed != letters[..length] && !(changed == letters[..length]));
        }
    }
}

test "comparing text twice" {
    let text = hide("b").toString();
    const before = text.compare(&"b".toString());
    text.push("c");
    assert(before == 0 && text.compare(&"b".toString()) == 1 && text.compare(&"c".toString()) == -1);
    assert(text == "bc" && text != "b");
    text.clear();
    assert(text == "" && text != "bc");
}

// What the loop finds decides twice: once for the loop, and once behind it.
function positionOf(list: []i32, wanted: i32, last: usize): usize {
    let at: usize = 0;
    while (at < list.length && at < last && list[at] != wanted) { at += 1; }
    return at;
}

test "conditions that decide each other" {
    assert(positionOf([4, 5, 6], 6, 9) == 2 && positionOf([4, 5, 6], 7, 9) == 3 && positionOf([4, 5, 6], 6, 1) == 1 && positionOf([], 1, 9) == 0);
    const both = (a: bool, b: bool): i32 => (a && b ? 1 : 0) + (a || b ? 2 : 0) + (a && !b ? 4 : 0);
    assert(both(hide(true), hide(true)) == 3 && both(hide(true), hide(false)) == 6 && both(hide(false), hide(true)) == 2 && both(hide(false), hide(false)) == 0);
}

// Returns before the first call, in several ways.
function early(n: i32, scale: f64, text: str, last: u64): f64 {
    if (n < 0) { return scale; }
    if (n == 0 || text.isEmpty()) { return last as f64 + scale; }
    const before = early(n - 1, scale * 2.0, text, last + 1);
    return before + early(-1, scale, text, last) + text.length as f64 + n as f64;
}

function clearAll(list: &mut Vector<i32>, depth: i32): void {
    if (depth == 0) { return; }
    if (list.isEmpty()) { return; }
    list.pop();
    clearAll(list, depth - 1);
    list.push(depth);
}

function firstLong(words: []str, from: usize): usize {
    let at = from;
    while (at < words.length) {
        if (words[at].length > 3) { return at; }
        at += 1;
    }
    return from == 0 ? words.length : firstLong(words, 0) + 100;
}

test "functions that return before their first call" {
    assert(early(-5, 1.5, "ab", 3) == 1.5);
    assert(early(0, 1.5, "ab", 3) == 4.5);
    assert(early(3, 1.5, "", 3) == 4.5);
    assert(early(3, 1.0, "ab", 3) == 33.0);
    let list = [1, 2, 3, 4].toVector();
    clearAll(&mut list, 2);
    assert(list == [1, 2, 1, 2].toVector());
    clearAll(&mut list, 9);
    assert(list == [6, 7, 8, 9].toVector());
    assert(firstLong(&["a", "long", "b"], 0) == 1);
    assert(firstLong(&["a", "long", "b"], 2) == 101);
    assert(firstLong(&["a"], 0) == 1);
}

struct Flags { kind: u8; isOpen: bool; count: u16; total: i32; place: u32; scale: f32; last: i8; }

function fill(flags: &mut Flags, count: u16): void {
    flags.kind = 7;
    flags.isOpen = true;
    flags.count = count;
    flags.count = 0x1234;
    flags.total = -2;
    flags.place = 0xFFFFFFFF;
    flags.scale = 1.5;
    flags.last = -1;
}

// The pointers can be the same.
function writeBoth(first: *mut u8, second: *mut u8): u8 {
    unsafe {
        *first = 1;
        *second = 2;
        first[1] = 3;
        return *first;
    }
}

test "constants next to each other in memory" {
    let flags = Flags { kind: 0, isOpen: false, count: 9, total: 1, place: 2, scale: 0.0, last: 5 };
    fill(&mut flags, 3);
    assert(flags.kind == 7 && flags.isOpen && flags.count == 0x1234 && flags.total == -2);
    assert(flags.place == 0xFFFFFFFF && flags.scale == 1.5 && flags.last == -1);
    let bytes: [u8; 4] = [9; 4];
    const start = &mut bytes[0] as *mut u8;
    assert(writeBoth(start, start) == 2 && bytes == [2, 3, 9, 9]);
    assert(writeBoth(start, unsafe { &mut start[1] as *mut u8 }) == 1 && bytes == [1, 3, 9, 9]);
}

function orders(left: i32, right: i32): [bool; 6] {
    const order = left.compare(&right);
    return [order < 0, order <= 0, order == 0, order != 0, order >= 0, order > 0];
}

function unsignedOrders(left: u64, right: u64): [bool; 6] {
    const order = left.compare(&right);
    return [order < 0, order <= 0, order == 0, order != 0, order >= 0, order > 0];
}

test "questions about an order" {
    assert(orders(-1, 1) == [true, true, false, true, false, false]);
    assert(orders(1, 1) == [false, true, true, false, true, false]);
    assert(orders(1, -1) == [false, false, false, true, true, true]);
    assert(unsignedOrders(1, 0xFFFFFFFFFFFFFFFF) == [true, true, false, true, false, false]);
    assert(unsignedOrders(7, 7) == [false, true, true, false, true, false]);
    assert(unsignedOrders(0xFFFFFFFFFFFFFFFF, 1) == [false, false, false, true, true, true]);
}

// Every index here is always inside of its list.
function countDown(given: u64): str {
    const names: [str; 5] = ["a", "b", "c", "d", "e"];
    let at = names.length;
    let rest = given;
    while (rest >= 5) {
        at -= 1;
        rest /= 5;
        if (names[at] == names[(rest % 5) as usize]) { return names[at]; }
    }
    return names[(rest % 5) as usize];
}

test "indexes that are always inside" {
    assert(countDown(4) == "e" && countDown(6) == "b" && countDown(24) == "e" && countDown(95) == "e" && countDown(777) == "b" && countDown(1000) == "b");
}

// Calls at the end become loops, and the arguments change places.
function divisor(a: u64, b: u64): u64 { return b == 0 ? a : divisor(b, a % b); }

function turn(rest: u32, a: i32, b: i32, c: i32): (i32, i32, i32) {
    if (rest == 0) { return (a, b, c); }
    return turn(rest - 1, b, c, a);
}

// Every round has text that somebody has to free.
function digits(rest: u32, text: String): String {
    if (rest == 0) { return text; }
    const next = `${rest % 10}${text}`;
    return digits(rest / 10, next);
}

// The address of a variable must not be that of the round before.
function furthest(rest: u32, before: &i32): i32 {
    const own = *before + 1;
    if (rest == 0) { return own; }
    return furthest(rest - 1, &own);
}

test "functions that end with a call of themselves" {
    assert(divisor(1071, 462) == 21 && divisor(0, 5) == 5 && divisor(0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF) == 0xFFFFFFFF);
    assert(turn(0, 1, 2, 3) == (1, 2, 3) && turn(1, 1, 2, 3) == (2, 3, 1) && turn(1001, 1, 2, 3) == (3, 1, 2));
    assert(digits(4096, String.new()) == "4096");
    assert(furthest(40, &1) == 42);
}

// An optional number of up to four bytes travels as one value.
function firstAbove(items: []u32, limit: u32): u32 | null {
    for (const item of items) { if (*item > limit) { return *item; } }
    return null;
}

function kinds(text: str): (usize, usize, u32) {
    let (small, large, last) = (0 as usize, 0 as usize, 0 as u32);
    for (const c of text.chars()) {
        if (c >= 'a' && c <= 'z') { small += 1; } else if (c as u32 > 0x7F) { large += 1; }
        last = c as u32;
    }
    return (small, large, last);
}

test "optional values in one register" {
    const items: [u32; 4] = [0, 7, 0xFFFFFFFF, 1];
    assert(firstAbove(&items, 0) == 7 && firstAbove(&items, 7) == 0xFFFFFFFF && firstAbove(&items, 0xFFFFFFFF) == null);
    assert(firstAbove(&[], 0) == null && (firstAbove(&items, 0xFFFFFFFF) ?? 5) == 5);
    assert(kinds("") == (0, 0, 0) && kinds("aZb") == (2, 0, 98) && kinds("zß€😀") == (1, 3, 0x1F600));
}

function countAbove(n: usize, k: usize): usize {
    let (i, above) = (0 as usize, 0 as usize);
    while (i != n + k) {
        if (i > n) { above += hide(1); }
        i += 1;
    }
    return above;
}

// Clang 21 drops the condition.
test "a loop that goes further than the number in its condition" {
    assert(countAbove(3, 1) == 0 && countAbove(66, 3) == 2);
}

function addAll(out: []mut i32, a: []i32, b: []i32): void { for (const i of 0..out.length) { out[i] = a[i] + b[i]; } }

function change(out: []mut u8, low: u8, high: u8): void {
    for (const i of 0..out.length) { out[i] = out[i] < low || out[i] == 200 ? low : out[i] > high ? high - 1 : out[i] >> 1; }
}

test "conditions and checks for many numbers at once" {
    const a = (0..100).collect();
    const b = a.iterate().map((x) => 7 - *x * 2).collect();
    let out = Vector.filled(0, 100);
    addAll(&mut out, &a, &b);
    assert(out.iterate().enumerate().every((item) => *item.1 == 7 - item.0 as i32));
    let bytes = (0..100 as u8).collect();
    bytes[40] = 200;
    change(&mut bytes, 10, 90);
    for (const i of 0..bytes.length) {
        const old = i as u8;
        assert(bytes[i] == (old < 10 || old == 40 ? 10 : old > 90 ? 89 : old >> 1));
    }
}

test "the sum that does not fit" panics "integer overflow" {
    let (a, b) = (Vector.filled(1, 50), Vector.filled(2, 50));
    (a[37], b[37]) = (2147483647, 1);
    let out = Vector.filled(0, 50);
    addAll(&mut out, &a, &b);
}

struct Version implements Ordered { major: i32; minor: i32; }

function isLetter(c: u8): bool { return c >= 'a' && c <= 'z' || 'A' <= c && c <= 'Z'; }

test "two questions that one comparison answers" {
    const list = [Version { major: 2, minor: 1 }, Version { major: 10, minor: -3 }, Version { major: 10, minor: 4 }, Version { major: -5, minor: 90 }];
    assert(list.iterate().max()!.minor == 4 && list.iterate().min()!.major == -5);
    assert(list[1] < list[2] && list[2] >= list[2] && !(list[2] < list[1]) && list[0] > list[3]);
    let letters = 0;
    for (const c of (0..256).map((n) => n as u8)) { if (isLetter(c)) { letters += 1; } }
    assert(letters == 52 && isLetter('a') && isLetter('Z') && !isLetter('{') && !isLetter('@') && !isLetter(255));
}

function largest<T extends Ordered>(items: []T): (T, T) {
    let (most, least) = (items[0], items[0]);
    for (const item of items) {
        if (*item > most) { most = *item; }
        if (*item < least) { least = *item; }
    }
    return (most, least);
}

test "iterators over many numbers" {
    const numbers = (0..100).map((n) => (n * 37 % 101) - 50).collect();
    assert(numbers.iterate().map((n) => *n as i64 * 3).sum() == numbers.iterate().sum() as i64 * 3);
    assert(*numbers.iterate().max()! == 50 && *numbers.iterate().min()! == -50);
    assert(largest(&numbers) == (50, -50));
    const small = numbers.iterate().map((n) => *n as i8).collect();
    assert(largest(&small) == (50, -50) && largest(&small[..3]) == (24, -50));
    const bytes = numbers.iterate().map((n) => (*n + 50) as u8).collect();
    assert(largest(&bytes) == (100, 0) && bytes.iterate().filter((b) => **b >= 90).count() == 11);
    assert(numbers.iterate().reverse().enumerate().map((item) => item.0 as i32 * *item.1).sum() == numbers.iterate().enumerate().map((item) => (99 - item.0 as i32) * *item.1).sum());
}

// The first sum is close to the end, and the other ones are not.
function totalFrom(start: u64, items: []u32): u64 {
    let total = start;
    for (const item of items) { total += *item as u64; }
    return total;
}

test "a wide sum close to the end" {
    const items = Vector.filled(1 as u32, 40);
    assert(totalFrom(7, &items) == 47 && totalFrom(0xFFFFFFFFFFFFFFFF - 40, &items) == 0xFFFFFFFFFFFFFFFF);
}

test "a wide sum that does not fit" panics "integer overflow" {
    println(totalFrom(0xFFFFFFFFFFFFFFFF - 39, &Vector.filled(1 as u32, 40)));
}

// A scan stays inside of the text, and the last one does not.
function word(text: str, start: usize): str {
    let end = start;
    while (end < text.length && text[end] != ' ') { end += 1; }
    return text[start..end];
}

function upTo(items: []i32, end: usize): i32 {
    let (i, sum) = (0 as usize, 0);
    while (i < end) { i += 1; }
    for (const item of &items[..i]) { sum += *item; }
    return sum;
}

test "parts of a text after a scan" {
    assert(word("one two", 0) == "one" && word("one two", 4) == "two" && word("one", 3) == "" && " a b ".trim() == "a b");
    assert("a\tb \u{b}\n c\u{e}d".words().map((part) => part.length).sum() == 5);
    assert(upTo([1, 2, 3], 2) == 3 && upTo([1, 2, 3], 3) == 6);
}

test "a scan from behind the text" panics "range out of bounds" { println(word("one", 5)); }

test "a scan that leaves the list" panics "range out of bounds" { println(upTo([1, 2, 3], 4)); }

test "what was the largest before something changed" {
    let numbers = (0..40).collect();
    let most = &numbers[0];
    for (const number of &numbers) { if (*number > *most) { most = number; } }
    const before = *most;
    numbers[39] = 7;
    assert(before == 39 && *numbers.iterate().max()! == 38 && *numbers[..1].iterate().max()! == 0 && numbers[..0].iterate().max() == null);
}

function little(b: []u8, at: usize): u32 { return b[at] as u32 | b[at + 1] as u32 << 8 | b[at + 2] as u32 << 16 | b[at + 3] as u32 << 24; }

function big(b: []u8, at: usize): u64 {
    let out: u64 = 0;
    for (const i of 0..8 as usize) { out = out << 8 | b[at + i] as u64; }
    return out;
}

function pair(b: []mut u8): u16 {
    const first = b[1];
    b[0] = 1;
    return b[0] as u16 | first as u16 << 8;
}

test "numbers from bytes" {
    let bytes = (1..20).map((n) => (n * 17 % 256) as u8).collect();
    assert(little(&bytes, 0) == 0x44332211 && little(&bytes, 15) == 0x43322110);
    assert(big(&bytes, 0) == 0x1122334455667788 && big(&bytes, 9) == 0xAABBCCDDEEFF1021);
    assert(pair(&mut bytes) == 0x2201);
}

test "bytes behind the end" panics "index 19 is out of bounds for length 19" {
    println(little(&(0..19).map((n) => n as u8).collect(), 16));
}

function turned(a: u32, b: u32, c: u32): u32 { return (a.rotateLeft(5) ^ b.rotateRight(11)) + (a & b ^ ~a & c) % 1000 + (c >> 9 & 127); }

test "bits that turn around" {
    assert(turned(0xDEADBEEF, 0x12345678, 0x0F0F0F0F) == (0xD5B7DDFB as u32 ^ 0xCF02468A) + 0x13261768 % 1000 + 7);
    const wide: u64 = 0x0123456789ABCDEF;
    assert(wide.rotateLeft(20) == 0x56789ABCDEF01234 && wide.rotateRight(4) == 0xF0123456789ABCDE && (wide >> 40 & 0xFFF) == 0x345);
}

function below(items: []u32, limit: u32): (u64, usize) {
    const found = items.iterate().filter((n) => *n < limit);
    return (items.iterate().filter((n) => *n < limit).map((n) => *n as u64).sum(), found.count());
}

// The sum only fits without the numbers that the filter leaves out.
function smallSum(items: []u8): u8 { return items.iterate().filter((n) => **n < 100).map((n) => *n).sum(); }

test "a filter and a sum in one loop" {
    const numbers = (0..100 as u32).collect();
    assert(below(&numbers, 10) == (45, 10) && below(&numbers, 0) == (0, 0) && below(&numbers, 1000) == (4950, 100) && below(&numbers[..0], 5) == (0, 0));
    assert(smallSum([200, 90, 255, 90, 101, 75]) == 255);
    const evens = numbers.iterate().filter((n) => **n % 2 == 0).filter((n) => **n % 3 == 0).map((n) => *n + 1).collect();
    assert(evens.length == 17 && evens[0] == 1 && evens[16] == 97);
}

test "a filter and a sum that does not fit" panics "integer overflow" { println(smallSum([200, 90, 255, 90, 101, 76])); }

// What `indexOf` finds, one place after the other.
function plainIndex(text: str, wanted: str): usize | null {
    for (const at of 0..text.length + 1) {
        if (at + wanted.length <= text.length && (0..wanted.length).every((n) => text[at + n] == wanted[n])) { return at; }
    }
    return null;
}

test "searches in texts of every short length" {
    let state: u32 = 7;
    for (const length of 0..45 as usize) {
        for (const size of 0..12 as usize) {
            for (const _ of 0..6) {
                let text = String.new();
                while (text.length < length) { state = state.wrappingMul(1664525).wrappingAdd(1013904223); text.push(["a", "b", "a"][(state >> 16) as usize % 3]); }
                const start = (state >> 8) as usize % (length + 1);
                const part = &text[start..(start + size).min(length)];
                assert(text.indexOf(part) == plainIndex(&text, part));
                assert(text.indexOf("c") == null && text.indexOf("bbbb") == plainIndex(&text, "bbbb") && text.indexOf("ab") == plainIndex(&text, "ab"));
            }
        }
    }
}

test "what split leaves between separators" {
    const parts = ", a,, b, \u{e9}, ".split(", ").collect();
    assert(parts == ["", "a,", "b", "\u{e9}", ""] && "x".split(", ").count() == 1 && "".split(",").count() == 1);
    assert("\u{e9}\u{e9}".split("\u{e9}").count() == 3);
}

test "a position that splits a character" panics "UTF-8" { println("a\u{e9}"[..("a\u{e9}".indexOf("\u{e9}") ?? 0) + 1]); }

struct Ball { x: f64; y: f64; z: f64; speed: (f32, f32); }

function push(a: &mut Ball, b: &Ball, k: f64): f64 {
    const (x, y, z) = (a.x - b.x, a.y - b.y, a.z - b.z);
    const force = k / (x * x + y * y + z * z);
    a.x += x * force;
    a.y += y * force;
    a.z += z * force;
    a.speed.0 = a.speed.0 * 0.5 + b.speed.0;
    a.speed.1 = a.speed.1 * 0.5 + b.speed.1;
    return force;
}

// The second number depends on what happened to the first one if `i` is `j`.
function chase(balls: []mut Ball, i: usize, j: usize): void {
    balls[i].x = balls[j].x * 2.0;
    balls[i].y = balls[j].x * 3.0;
    const x = balls[j].x + 1.0;
    balls[i].y += 1.0;
    const y = balls[j].y + 1.0;
    balls[i].x = x;
    balls[i].y = y;
}

test "two fields at once" {
    let a = Ball { x: 3.0, y: 2.0, z: 1.0, speed: (1.0, 2.0) };
    const b = Ball { x: 1.0, y: 1.0, z: -1.0, speed: (0.5, -4.0) };
    assert(push(&mut a, &b, 18.0) == 2.0 && a.x == 7.0 && a.y == 4.0 && a.z == 5.0 && a.speed == (1.0, -3.0));
    let balls = [Ball { ...b }, Ball { ...b, x: 10.0, y: 20.0 }];
    chase(&mut balls, 0, 1);
    assert(balls[0].x == 11.0 && balls[0].y == 21.0);
    chase(&mut balls, 1, 1);
    assert(balls[1].x == 21.0 && balls[1].y == 62.0);
}

struct Cell { value: i32; next: i32; }

const NONE: u32 = 0xFFFFFFFF;

function position(items: []i32, wanted: i32): u32 {
    for (const i of 0..items.length) { if (items[i] == wanted) { return i as u32; } }
    return NONE;
}

// Asks again what the search knew already.
function valueAfter(items: []i32, wanted: i32): i32 {
    const at = position(items, wanted);
    if (at == NONE) { return -1; }
    return items[at as usize + 1];
}

// What `cell.value` is depends on the way, and `other` may be the same cell.
function settle(cell: &mut Cell, other: &mut Cell, test: i32): i32 {
    if (test > 0) { cell.value = test; } else if (test == 0) { cell.value = cell.next; } else { other.value = 9; }
    const first = cell.value;
    other.value = first + 1;
    return first * 100 + cell.value;
}

// Which cell it is depends on the way too.
function chosen(cells: []mut Cell, n: usize, m: usize, isFirst: bool): i32 {
    const sum = isFirst ? cells[n].value : cells[m].value * 2;
    const at = isFirst ? n : m;
    return sum * 1000 + cells[at].value;
}

test "what each way to a place knows" {
    const items = [5, 7, 9];
    assert(valueAfter(&items, 5) == 7 && valueAfter(&items, 7) == 9 && valueAfter(&items, 8) == -1 && valueAfter(&items[..0], 8) == -1);
    let (a, b) = (Cell { value: 1, next: 4 }, Cell { value: 2, next: 6 });
    assert(settle(&mut a, &mut b, 3) == 303 && b.value == 4);
    assert(settle(&mut a, &mut b, 0) == 404 && b.value == 5);
    assert(settle(&mut a, &mut b, -1) == 404 && b.value == 5);
    let cells = [Cell { value: 3, next: 0 }, Cell { value: 4, next: 0 }];
    assert(chosen(&mut cells, 0, 1, true) == 3003 && chosen(&mut cells, 0, 1, false) == 8004);
}

test "a search at the end of a list" panics "index 3 is out of bounds for length 3" { println(valueAfter([5, 7, 9], 9)); }

test "texts that differ in one place" {
    for (const length of 0..40 as usize) {
        const text = (0..length).map((n) => "abcdefg"[n % 7..n % 7 + 1]).collect().join("");
        const same = `${text}`;
        assert(text == same && !(text == `${text}x`) && !(`x${text}` == `y${text}`));
        for (const at of 0..length) { assert(text != `${text[..at]}-${text[at + 1..]}`); }
    }
}
