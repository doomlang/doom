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
test "a panic after waiting" panics "later" {
    await sleep(Duration.fromMilliseconds(1));
    panic("a bit later");
}
test "a panic in another thread" panics "in a thread" {
    if (system() == System.Wasi) { panic("no panic in a thread, WASI has none"); }
    const _ = Thread.start(() => panic("in a thread")).expect("start").join();
}
