import { run, spawn, yieldNow } from "std/async";

async function show(text: &String): void {
    await yieldNow();
    println(text);
}

function dangling(): Future<void> {
    const text = String.from("gone");
    return show(&text); //! 'text' does not live long enough
}

async function background(): void {
    const text = String.from("local"); //! 'text' cannot be changed
    await spawn(show(&text)); //! 'text' does not live long enough
}

function changed(): void {
    let text = String.from("a");
    const future = show(&text);
    text.push("b"); //! 'text' cannot be changed
    run(future);
}

async function moved(text: String): String {
    const other = text;
    await yieldNow();
    println(&text); //! 'text' was moved
    return other;
}

function main(): void {
    run(dangling());
    run(background());
    changed();
    println(run(moved(String.from("m"))));
}
