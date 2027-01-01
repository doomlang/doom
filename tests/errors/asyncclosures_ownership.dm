// Futures that borrow.
import { sleep, yieldNow } from "std/async";
import { Duration } from "std/time";

function leak(): Future<i32> {
    const number = 1;
    return async { await yieldNow(); return number; }; //! 'number'
}

async function changed(): void {
    let found = 0;
    const inner = async (value: i32) => { await yieldNow(); return value + found; };
    found = await inner(2); //! 'found' cannot be changed, moved, or mutably borrowed while it is borrowed
    found += await inner(3);
}

async function moved(): void {
    const text = `text`;
    const later = async move { await sleep(Duration.fromSeconds(1)); return text.length; };
    println(text); //! 'text' was moved
    println(await later);
}

function main(): void {}
