import { readText } from "std/fs";

function fail(depth: i32): i32 {
    if (depth == 0) { panic("bad table"); }
    return fail(depth - 1);
}

function forever(): i32 {
    while (true) {}
    return 1;
}

function endless(n: i32): i32 {
    return endless(n + 1);
}

function add(n: u8): u8 {
    return n + 200;
}

extern "C" { const LIMIT: i32; }
comptime const COPY = unsafe { LIMIT }; //! the C variable 'LIMIT' cannot be used at compile time
comptime const FAILED = fail(3); //! bad table
comptime const LONG = forever(); //! compile-time code runs too long
comptime const DEEP = endless(0); //! compile-time code recurses too deeply
comptime const FILE = readText("x").isOk(); //! the C function 'doom_rt_open' cannot be called at compile time

function main(): void {
    println(comptime add(100)); //! integer overflow
}
const wide: i128 = comptime { let x: i128 = 5; x * 3 }; //! 128-bit integers cannot be computed at compile time
const narrow: u64 = comptime { let x: u64 = 5; (x as u128 >> 1) as u64 }; //! 128-bit integers cannot be computed at compile time

kernel twice(index: usize, out: []mut i32): void {
    out[index] *= 2;
}

function doubled(): i32 {
    let list = [1, 2, 3];
    twice.dispatch(3, &mut list);
    return list[2];
}

const DOUBLED = comptime { doubled() }; //! compile-time code cannot use graphics cards
