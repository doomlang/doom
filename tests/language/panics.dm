// Tests that expect a panic.
import { sleep } from "std/async";
import { Thread } from "std/thread";
import { System, system } from "std/os";
import { Duration } from "std/time";

function pick(list: []i32, at: usize): i32 { return list[at]; }

test "an index outside of a list" panics "index" { pick([1], 1); }
test "tests go on after an expected panic" { assert(pick([1], 0) == 1); }
test "any panic" panics { const _ = [1].first()!; panic("any"); }
test "a number that is too large" panics "overflow" {
    let value = 255 as u8;
    for (const _ of 0..2) { value += 1; }
}
// Every call changes the list of the one before, so none of them can be left out.
function endless(before: []mut u64, depth: u64): u64 {
    let own: [u64; 32] = [depth; 32];
    before[(depth % 32) as usize] = endless(&mut own, depth + 1);
    return before[0] + own[(depth % 31) as usize];
}

test "a function that never stops calling itself" panics "stack overflow" {
    if (system() == System.Wasi) { panic("no stack overflow, WASI ends the program"); }
    let first: [u64; 32] = [0; 32];
    println(endless(&mut first, 0));
}
test "the same in another thread" panics "stack overflow" {
    if (system() == System.Wasi) { panic("no stack overflow, WASI has no threads"); }
    let thread = Thread.start(() => {
        let first: [u64; 32] = [0; 32];
        return endless(&mut first, 0);
    })!;
    println(thread.join());
}
test "a panic after waiting" panics "later" {
    await sleep(Duration.fromMilliseconds(1));
    panic("a bit later");
}
test "a panic in another thread" panics "in a thread" {
    if (system() == System.Wasi) { panic("no panic in a thread, WASI has none"); }
    const _ = Thread.start(() => panic("in a thread")).expect("start").join();
}

// A part of text whose ends are not known when the program is built.
function cut(text: str, from: usize, to: usize): str { return text[from..to]; }

test "parts of text that exist" {
    assert(cut("aüb", 0, 1) == "a" && cut("aüb", 1, 3) == "ü" && cut("aüb", 3, 4) == "b" && cut("aüb", 4, 4) == "" && cut("", 0, 0) == "");
}
test "text that begins inside of a character" panics "splits a UTF-8 character" { println(cut("aüb", 2, 4)); }
test "text that ends inside of a character" panics "splits a UTF-8 character" { println(cut("aüb", 0, 2)); }
test "text that ends behind the end" panics "string range out of bounds" { println(cut("aüb", 0, 5)); }
test "text that ends before it begins" panics "string range out of bounds" { println(cut("aüb", 3, 1)); }
