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
