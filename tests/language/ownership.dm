// Destruction order, moves, and borrowing.
import { replace, swap } from "std/memory";

struct Noisy {
    name: str;
    log: *mut String;

    function drop(self: &mut Noisy): void {
        unsafe { (&mut *self.log).push(self.name); }
    }
}

function noisy(name: str, log: &mut String): Noisy {
    return Noisy { name: name, log: log as *mut String };
}

function consume(value: Noisy): void {
    unsafe { (&mut *value.log).push("<"); }
}

test "values are destroyed in reverse order" {
    let log = String.new();
    {
        const _a = noisy("a", &mut log);
        const _b = noisy("b", &mut log);
    }
    assert(log == "ba", log.asStr());
}

test "moved values are destroyed by their new owner" {
    let log = String.new();
    {
        const a = noisy("a", &mut log);
        const _b = noisy("b", &mut log);
        consume(a);
        const _c = noisy("c", &mut log);
    }
    assert(log == "<acb", log.asStr());
}

test "conditional moves" {
    for (const take of [true, false]) {
        let log = String.new();
        {
            const a = noisy("a", &mut log);
            if (*take) { consume(a); }
        }
        assert(log == (*take ? "<a" : "a"), log.asStr());
    }
}

test "partial moves" {
    let log = String.new();
    {
        const pair = (noisy("a", &mut log), noisy("b", &mut log));
        consume(pair.1);
    }
    assert(log == "<ba", log.asStr());
}

test "assignment destroys the old value" {
    let log = String.new();
    {
        let value = noisy("a", &mut log);
        value = noisy("b", &mut log);
        assert(value.name == "b", "new value");
    }
    assert(log == "ab", log.asStr());
}

test "containers destroy their elements" {
    let log = String.new();
    {
        let items = Vector<Noisy>.new();
        items.push(noisy("a", &mut log));
        items.push(noisy("b", &mut log));
        items.push(noisy("c", &mut log));
        const _ = items.pop();
        const _kept = items.removeAt(0);
    }
    assert(log == "cab", log.asStr());
}

test "matching moves payloads" {
    let log = String.new();
    {
        const maybe: Noisy | null = noisy("a", &mut log);
        match (maybe) {
            Some(value) => { consume(value); },
            None => {},
        }
    }
    assert(log == "<a", log.asStr());
}

test "early returns run destructors" {
    let log = String.new();
    const run = (stop: bool, target: &mut String): i32 => {
        const _a = noisy("a", target);
        if (stop) { return 1; }
        const _b = noisy("b", target);
        return 2;
    };
    assert(run(true, &mut log) == 1 && run(false, &mut log) == 2, "results");
    assert(log == "aba", log.asStr());
}

test "references" {
    let a = String.from("a");
    let b = String.from("b");
    swap(&mut a, &mut b);
    const old = replace(&mut a, String.from("c"));
    assert(a == "c" && b == "a" && old == "b", "swap and replace");
    let numbers = Vector.from([1, 2, 3]);
    for (const number of &mut numbers) { *number *= 2; }
    assert(numbers == Vector.from([2, 4, 6]), "mutable iteration");
}
