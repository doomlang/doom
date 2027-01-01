import { run, yieldNow } from "std/async";

function plain(): void {
    await yieldNow(); //! 'await' is only allowed in async functions, write 'async function'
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
async function text(): Result<String, String> { return Ok("a".toString()); }
async function habits(): Result<void, String> {
    const _ = await text().map((value) => value.length); //! has no method 'map', wait for its value first, as in '(await ...).map'
    const _ = text()?; //! operator '?' needs an optional value or a Result, found Future<Result<String, String>>, write 'await' before it
    return Ok();
}
