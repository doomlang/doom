import { run, yieldNow } from "std/async";

function plain(): void {
    await yieldNow(); //! 'await' is only allowed in async functions
}

async function wrong(): i32 {
    const x = await 5; //! 'await' needs a Future, found i32
    return "text"; //! expected i32, found str
}

async function missing(): i32 { //! 'missing' can end without returning i32
    await yieldNow();
}

async function cleanup(): void {
    defer await yieldNow(); //! 'await' is not allowed in a deferred statement
}

async function forgotten(): void {
    yieldNow(); //! this Future never runs
}

function main(): void {
    run(forgotten());
    plain();
    run(cleanup());
    const _a = run(wrong());
    const _b = run(missing());
}
