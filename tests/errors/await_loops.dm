// Loops that wait, over things that do not.
import { every } from "std/async";
import { Duration } from "std/time";

struct Plain {}

async function main(): void {
    for await (const _ of 0..3) {} //! the numbers of a range are there at once, write 'for' without 'await'
    const list = [1, 2];
    for await (const _ of &list) {} //! &[i32; 2] has its items at once, write 'for' without 'await'
    for await (const _ of Plain {}) {} //! Plain has no method 'nextAsync' to wait for
    for (const _ of every(Duration.fromSeconds(1))) {} //! Ticks cannot be iterated without waiting, write 'for await'
    const found: Result<i32, str> = Ok(1);
    println(found ?? 2); //! operator '??' needs an optional value, found Result<i32, str>, call 'ok()' to ignore the error
}

function plain(): void {
    for await (const _ of every(Duration.fromSeconds(1))) {} //! 'await' is only allowed in async functions
}
