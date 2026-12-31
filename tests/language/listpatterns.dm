// Patterns for the elements of arrays, slices, and vectors.
import { assertText } from "std/testing";

function run(args: []str): String {
    return match (args) {
        [] | ["help", ..] => "help".toString(),
        ["add", name] => `add ${name}`,
        ["add", first, .., last] => `add ${first} to ${last}`,
        ["remove", ..names] if (names.length > 0) => `remove ${names.length}`,
        [other, ..] => `unknown ${other}`,
    };
}

test "commands match their words" {
    assertText(run([]), "help");
    assertText(run(["help", "add"]), "help");
    assertText(run(["add", "a"]), "add a");
    assertText(run(["add", "a", "b", "c"]), "add a to c");
    assertText(run(["remove", "a", "b"]), "remove 2");
    assertText(run(["remove"]), "unknown remove");
    assertText(run(["add"]), "unknown add");
}

function sum(values: []i32): i32 {
    return match (values) {
        [] => 0,
        [first, ..rest] => *first + sum(rest),
    };
}

function isPalindrome(text: []u8): bool {
    return match (text) {
        [first, ..middle, last] => *first == *last && isPalindrome(middle),
        _ => true,
    };
}

test "the rest of a list is a slice" {
    assert(sum([1, 2, 3, 4]) == 10);
    assert(isPalindrome("abcba".bytes()) && isPalindrome("abba".bytes()) && !isPalindrome("abca".bytes()));
    const all = [1, 2, 3];
    assert(all is [..rest] && rest.length == 3);
}

test "vectors and arrays match" {
    let names = Vector.from(["tea".toString(), "bread".toString()]);
    assert(names is ["tea", _]);
    if (!(&names is [first, second])) { panic("two names"); }
    assertText(first, "tea");
    assertText(second, "bread");
    assert(names.length == 2);
    const pairs = [(1, Some(2)), (3, null)];
    const result = match (&pairs) {
        [(_, null), ..] => 0,
        [(a, Some(b)), (c, _)] => *a + *b + *c,
    };
    assert(result == 6);
    const flags = [true, false];
    const count = match (flags) { [true, true] => 2, [false, false] => 0, [true, _] | [_, true] => 1 };
    assert(count == 1);
}

test "patterns change elements" {
    let values = Vector.from([1, 2, 3]);
    if (&mut values is [_, second, ..]) { *second = 20; }
    assert(values == Vector.from([1, 20, 3]));
    let pair = [1, 2];
    if (&mut pair is [a, b]) {
        const old = *a;
        *a = *b;
        *b = old;
    }
    assert(pair is [2, 1]);
    if (&mut values is [_, ..rest]) { rest[1] = 9; }
    assert(values is [1, 20, 9]);
    const (left, right) = (&mut pair[0], &mut pair[1]);
    *left += 1;
    *right += 1;
    assert(pair is [3, 2]);
}
