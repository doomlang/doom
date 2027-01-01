// A task that borrows a variable is one mistake.
import { spawn } from "std/async";

async function show(count: &i32): void { println(*count); }

async function main(): void {
    const port = 1 + 2;
    const task = await spawn(async { await show(&port); }); //! 'port' does not live long enough for this borrow
    await task.join();
}
