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

test "variables that get their value later" {
    let log = String.new();
    for (const early of [true, false]) {
        let number: i32;
        let value: Noisy;
        if (*early) {
            number = 1;
            value = noisy("a", &mut log);
        } else {
            number = 2;
            value = noisy("b", &mut log);
        }
        assert(number == (*early ? 1 : 2) && value.name == (*early ? "a" : "b"));
        let unused: Noisy;
        if (number == 2) { unused = noisy("c", &mut log); }
        value = noisy("d", &mut log);
    }
    assert(log == "adbcd" || log == "adbdc", log.asStr());
    let table: [u32; 4];
    table = [7; 4];
    table[1] = 3;
    assert(table == [7, 3, 7, 7]);
}

test "several variables change together" {
    let (a, b) = (1, 2);
    (a, b) = (b, a + b);
    assert(a == 2 && b == 3);
    let words = Vector.from([String.from("x"), String.from("y")]);
    let last = String.from("z");
    let pair = (0, 0.0);
    (words[0], last, pair.1) = (last, replace(&mut words[1], String.from("w")), 2.5);
    assert(words.asSlice().join("") == "zw" && last == "y" && pair.1 == 2.5);
    const swapped = comptime {
        let (x, y) = (1, 2);
        let z: i32;
        z = 10;
        (x, y) = (y, x);
        x * z + y
    };
    assert(swapped == 21);
}
