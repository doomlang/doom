// Functions that run once can give away what they captured.
struct Noisy {
    name: String;
    log: *mut Vector<String>;

    function drop(self: &mut Noisy): void { unsafe { (*self.log).push(self.name.clone()); } }
}
struct Job { work: (move once () => void) | null; }

function run<R>(task: once () => R): R { return task(); }
function skip(task: once () => void): void {}
function maybe(task: once (i32) => String, go: bool): String { return go ? task(3) : "no".toString(); }
function reusable(task: move () => i32): i32 { return task() + run(task); }
function make(text: String): move once () => String { return move () => text; }
function eat(value: Noisy): usize { return value.name.length; }

test "a closure gives away what it owns" {
    const text = "hi".toString();
    assert(run(move () => text) == "hi");
    const other = "ab".toString();
    assert(maybe(move (n) => other.repeat(n as usize), true) == "ababab");
    const unused = "x".toString();
    assert(maybe(move (n) => { const own = unused; return own; }, false) == "no");
    assert(make("made".toString())() == "made");
    const nested = "nested".toString();
    assert(run(move () => run(move () => nested)) == "nested");
}

test "values end once, whether the closure runs or not" {
    let log = Vector<String>.new();
    const at = &mut log as *mut Vector<String>;
    const a = Noisy { name: "a".toString(), log: at };
    assert(run(move () => eat(a)) == 1);
    const b = Noisy { name: "b".toString(), log: at };
    skip(move () => { eat(b); });
    const c = Noisy { name: "c".toString(), log: at };
    const d = Noisy { name: "dd".toString(), log: at };
    // Only one of them is given away.
    assert(run(move () => {
        if (c.name == "x") { eat(c); }
        return eat(d);
    }) == 2);
    let job = Job { work: null };
    const e = Noisy { name: "e".toString(), log: at };
    job.work = Some(move () => { eat(e); });
    if (job.work.take() is Some(work)) { work(); }
    assert(log.join(" ") == "a b dd c e");
}

test "captured variables change" {
    let list = Vector.of([1]);
    let count = 0;
    assert(run(move () => {
        list.push(2);
        count += 1;
        const all = list;
        return all.length as i32 + count;
    }) == 3);
    assert(count == 0);
    // Functions that can run again fit, too.
    assert(reusable(move () => 2) == 4);
    assert(run(() => 5) == 5);
}

function total(): usize {
    const text = "abc".toString();
    return run(move () => {
        const own = text;
        return own.length;
    });
}
const TOTAL: usize = total();

test "at compile time" {
    assert(TOTAL == 3);
}

function later(task: once (i32) => Future<String>): Future<String> { return task(2); }

async function spell(text: String, times: i32): String { return text.repeat(times as usize); }

test "async closures that run once own plain values" {
    const text = "ab".toString();
    assert(await later(async move (times) => await spell(text, times)) == "abab");
    let list = Vector.of([1]);
    assert(await later(async move (times) => {
        list.push(times);
        const all = list;
        return `${all}`;
    }) == "[1, 2]");
}

test "async blocks and closures give away what they own" {
    const text = "x".toString();
    assert(await async move { const own = text; return own; } == "x");
    const grow = async (word: String) => { const own = word; return own.length; };
    assert(await grow("four".toString()) == 4);
}

function visit<R>(value: i32, use: once (&i32) => R): R { return use(&value); }
function pass(use: once (&i32) => i32): i32 { return visit(4, use); }
function plain(use: (&i32) => i32): i32 { return pass(use); }
function owned(use: move once (&i32) => i32): i32 { return pass(use); }

test "functions that run once can also borrow" {
    let sum = 0;
    visit(2, (value) => { sum += *value; });
    assert(plain((value) => { sum += *value; return sum; }) == 6 && sum == 6);
    assert(owned(move (value) => *value * 2) == 8);
    const text = "a".toString();
    assert(visit(1, (_) => text.length) == 1);
    const own = visit(1, move (_) => text);
    assert(own == "a");
    const shown = own.asStr();
    assert(run(() => shown) == "a");
}

test "values that a borrowed function owns end once" {
    let log = Vector<String>.new();
    const at = &mut log as *mut Vector<String>;
    const a = Noisy { name: "a".toString(), log: at };
    assert(visit(1, move (_) => eat(a)) == 1);
    const b = Noisy { name: "b".toString(), log: at };
    const unused = (use: once (&i32) => usize): i32 => 3;
    assert(unused(move (_) => eat(b)) == 3);
    const c = Noisy { name: "c".toString(), log: at };
    assert(owned(move (_) => eat(c) as i32) == 1);
    assert(log.join(" ") == "a b c");
}
