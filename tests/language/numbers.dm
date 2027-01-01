// Variables that start with a plain number and get their type from their uses.
import { assertEqual } from "std/testing.dm";

function vowels(text: str): usize {
    let i = 0;
    let count = 0;
    while (i < text.length) {
        if ("aeiou".bytes().contains(&text[i])) { count += 1; }
        i += 1;
    }
    return count;
}

function identity(size: usize): Vector<f64> {
    let out = Vector<f64>.new();
    for (let row = 0; row < size; row += 1) {
        for (let column = 0; column < size; column += 1) { out.push(row == column ? 1.0 : 0.0); }
    }
    return out;
}

test "a comparison decides the type of a counter" {
    assertEqual(vowels("education"), 5);
    assertEqual(identity(3).length, 9);
}

test "a sum becomes a number with a fraction" {
    let total = 0;
    for (const price of [1.5, 2.25]) { total += *price; }
    assertEqual(total, 3.75);
}

test "a closure and a loop decide" {
    let steps = 0;
    const size: usize = 4;
    const add = () => { steps += size; };
    for (const _ of 0..3) { add(); }
    assertEqual(steps, 12 as usize);
    let sum: u64 = 0;
    for (const i of 0..5) { sum += i; }
    assertEqual(sum, 10 as u64);
}

test "a number that a later variable uses" {
    const start = 2;
    const next = start + 1;
    const wanted: u8 = next;
    assertEqual(wanted, 3 as u8);
}

test "without another use, a number stays i32" {
    const number = 5;
    const exact: i32 = number;
    assertEqual(exact, 5);
}

function small(value: u16, text: str): usize { return value as usize + text.length; }

test "numbers in tuples, lists, and branches" {
    let (longest, count) = (0, 0);
    for (const word of ["a", "bcd", "ef"]) {
        longest = longest.max(word.length);
        count += 1;
    }
    assertEqual(longest, 3 as usize);
    assertEqual(count, 3);

    const isMissing = count == 3;
    const (code, text) = isMissing ? (404, "missing") : (200, "ok");
    assertEqual(small(code, text), 411);
    const (other, _) = match (count) { 1 => (1, "a"), 2 => (2, "b"), _ => (3, "c") };
    assertEqual(small(other, ""), 3);
    const size = match (count) { 1 => 10, _ => 20 };
    assertEqual(small(size, ""), 20);

    let totals = [0; 3];
    for (const word of ["a", "bcd"]) { totals[0] += word.length; }
    assertEqual(totals[0], 4 as usize);
    let prices = [0, 0];
    prices[1] += 2.5;
    assertEqual(prices[1], 2.5);
}

const HIGHEST = u32.MAX;

function span<T extends Integer & Display>(): String { return `${T.MIN}..${T.MAX}`; }

test "the limits of numbers" {
    assert(i32.MAX == 2147483647 && i32.MIN == -2147483648);
    assert(HIGHEST == 4294967295 && u8.MIN == 0);
    assert(i64.MAX as u64 == u64.MAX / 2);
    assert(usize.MAX == ~(0 as usize));
    assert(f64.MAX > 1e308 && f64.MIN == -f64.MAX);
    assert(f32.MAX as f64 < f64.MAX);
    assert(span<i8>() == "-128..127");
    let least = i32.MAX;
    for (const value of [4, 2, 8]) { least = least.min(*value); }
    assert(least == 2);
}
