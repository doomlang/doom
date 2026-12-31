// Constants that borrow other values, functions of nothing, and blocks after `??`.
import { assertEqual } from "std/testing";

struct Command implements Copy { name: str; words: []str; }
struct Group { name: str; commands: []Command; limit: &i32; }
enum Shape { Line(points: []i32), Named(name: str, command: &Command), Empty }

const PAIRS: [](str, []str) = &[("a", &["x", "y"]), ("b", &[])];
const COMMANDS: []Command = &[Command { name: "add", words: &["a", "add"] }, Command { name: "none", words: &[] }];
const GROUPS: []Group = &[
    Group { name: "first", commands: COMMANDS, limit: &5 },
    Group { name: "second", commands: &[Command { name: "inner", words: &["deep"] }], limit: &twice(4) },
];
const SHAPES: []Shape = &[Shape.Line(&[1, 2, 3]), Shape.Named("n", &Command { name: "c", words: &["w"] }), Shape.Empty];
const NAMES: []String = &["one".toString(), join(&["t", "wo"])];
const MAYBE: []i32 | null = Some(&[7, 8]);
const GRID: [][]i32 = &[&[1, 2], &[3]];
comptime const TABLE: []Command = &[Command { name: "table", words: &["early"] }];

function twice(value: i32): i32 { return value * 2; }
function join(parts: []str): String { return parts.join(""); }

test "constants keep what they borrow" {
    assertEqual(PAIRS[0].1[1], "y");
    assertEqual(PAIRS[1].1.length, 0);
    assertEqual(GROUPS[0].commands[0].words[1], "add");
    assertEqual(GROUPS[1].commands[0].words[0], "deep");
    assertEqual(*GROUPS[0].limit + *GROUPS[1].limit, 13);
    assert(NAMES[1] == "two");
    assertEqual(MAYBE![1], 8);
    assertEqual(GRID[1][0], 3);
    assertEqual(TABLE[0].words[0], "early");
    let total = 0;
    for (const shape of SHAPES) {
        match (shape) {
            Line(points) => { for (const point of *points) { total += *point; } },
            Named(name, command) => { total += (name.length + command.words[0].length) as i32; },
            Empty => { total += 100; },
        }
    }
    assertEqual(total, 108);
}

function words(): []str { return &["kept", "for", "good"]; }
function nested(): [](str, []str) { return &[("a", &["b", "c"])]; }

test "lists of literals live as long as the program" {
    assertEqual(words()[2], "good");
    assertEqual(nested()[0].1[1], "c");
}

function finish(log: &mut Vector<str>, fails: bool): Result<void, str> {
    log.push("finish");
    return fails ? Err("failed") : Ok();
}

function apply<T, U>(value: T, change: (T) => U): U { return change(value); }

function each<T, E>(result: Result<T, E>, change: (T, i32) => i32): i32 {
    return match (result) {
        Ok(value) => change(value, 4),
        Err(_) => 0,
    };
}

test "functions of a void type parameter take nothing" {
    let log = Vector<str>.new();
    assert(finish(&mut log, false).andThen(() => finish(&mut log, false)).isOk());
    assert(finish(&mut log, true).andThen(() => finish(&mut log, false)).isErr());
    assertEqual(log.length, 3);
    assert(finish(&mut log, false).map(() => 5).ok() == 5);
    assertEqual(each(finish(&mut log, false), (n) => n + 1), 5);
    assertEqual(apply(3, (n: i32) => n + 1), 4);
}

function port(text: str): i32 {
    const value = text.parseI32() ?? {
        if (text.isEmpty()) { return -1; }
        return -2;
    };
    return value;
}

test "a block after ?? leaves or gives a value" {
    assertEqual(port("80"), 80);
    assertEqual(port(""), -1);
    assertEqual(port("x"), -2);
    let missing = 0;
    let sum = 0;
    for (const text of ["1", "a", "2"]) {
        sum += text.parseI32() ?? {
            missing += 1;
            continue;
        };
        sum += text.parseI32() ?? { 0 };
    }
    assertEqual(sum, 6);
    assertEqual(missing, 1);
    const first: i32 | null = null;
    const second: i32 | null = null;
    assertEqual(first ?? second ?? { const base = 20; base + 1 }, 21);
}
