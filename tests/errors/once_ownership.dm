// Calls of functions that run once, and what they give away.
function eat(value: String): usize { return value.length; }
function run(task: once () => usize): usize { return task(); }
function twice(task: once () => usize): usize { return task() + task(); } //! 'task' was moved and can no longer be used
function loops(task: once () => void): void {
    for (const _ of 0..2) { task(); } //! 'task' was moved and can no longer be used
}

function main(): void {
    const a = "a".toString();
    run(move () => eat(a) + eat(a)); //! 'a' was moved and can no longer be used
    const c = "c".toString();
    run(move () => eat(c));
    println(c); //! 'c' was moved and can no longer be used
}

function view(task: once () => str): usize { return task().length; }

function results(): void {
    const a = "a".toString();
    view(move () => a.asStr()); //! 'a' does not live long enough for this borrow
    const b = "b".toString();
    const shown = b.asStr();
    view(move () => shown);
}

function again(task: move once () => usize): usize { return run(task) + run(task); } //! 'task' was moved and can no longer be used
function pass(task: once () => usize): usize { return run(task) + run(task); } //! 'task' was moved and can no longer be used

function refer(): void {
    const a = "a".toString();
    const kept = own(move () => a.asStr()); //! 'a' does not live long enough for this borrow
    println(kept);
}

function own<R>(task: once () => R): R { return task(); }
