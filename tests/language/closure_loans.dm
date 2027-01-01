// Iterators with closures that read `self` do not keep it borrowed.
struct Names { list: Vector<String>; log: Vector<String>; source: str; }

extend Names {
    function text(self: &Names, i: usize): str { return self.list[i]; }
    function report(self: &mut Names, message: String): void { self.log.push(message); }

    function describe(self: &mut Names, first: usize, second: usize): usize {
        const names = [first, second].iterate().map((i) => `'${self.text(*i)}'`).collect().join(" and ");
        self.report(names);
        return self.log.length;
    }
}

test "a chain with a closure gives back what it borrowed" {
    let names = Names { list: Vector.of([`a`, `b`]), log: Vector.new(), source: "" };
    assert(names.describe(0, 1) == 1 && names.describe(1, 0) == 2);
    assert(names.log[0] == "'a' and 'b'" && names.log[1] == "'b' and 'a'");
}

test "a closure in a closure changes and reads the same variable" {
    let number = 1;
    let seen = Vector.new();
    const outer = (): void => {
        const inner = (): void => {
            number += 1;
            seen.push(number);
            const innermost = (): void => { number *= 2; seen.push(number); };
            innermost();
        };
        inner();
        inner();
    };
    outer();
    assert(number == 10 && seen == [2, 4, 5, 10]);
}
