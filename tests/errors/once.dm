// Functions that run once.
function eat(value: String): usize { return value.length; }
function run(task: once () => usize): usize { return task(); }
function again(task: move () => usize): usize { return task() + task(); }
function view(task: () => usize): usize { return task() + task(); }
function forward(task: once () => usize): usize { return again(task); } //! expected move () => usize, found once () => usize
function lend(task: once () => usize): usize { return view(task); } //! expected () => usize, found once () => usize
function lent(task: &(once () => void)): void { task(); } //! cannot move once () => void out of a reference

function text(task: once () => str): usize { return task().length; }
// The text could be a part of what the function owns.
function shown(task: move () => str): usize { return text(task); } //! expected once () => str, found move () => str

function main(): void {
    const a = "a".toString();
    run(() => eat(a)); //! this function must own 'a', write 'move' before its parameters
    const b = "b".toString();
    again(move () => eat(b)); //! cannot move captured String out of its scope, a closure can run more than once
}
