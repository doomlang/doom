// Alternatives of a pattern that give names to parts of a value.
enum Shape { Circle(radius: f64), Square(side: f64), Cube(side: f64), Rect(w: f64, h: f64), Nothing }
enum Word { Plain(text: String), Quoted(text: String), Pair(a: String, b: String), Number(value: i32) }
struct Size { width: i32; height: i32; }

let destroyed = 0;
struct Counted { name: String; }
extend Counted implements Drop { function drop(self: &mut Counted): void { unsafe { destroyed += 1; } } }
enum Holder { Left(it: Counted), Right(it: Counted), Both(one: Counted, two: Counted) }

function measure(shape: &Shape): f64 {
    return match (shape) { Square(side) | Cube(side) => side * side, Circle(a) | Rect(a, _) => *a, Nothing => 0.0 };
}

function textOf(word: Word): String {
    return match (word) { Plain(text) | Quoted(text) | Pair(text, _) => text, Number(value) => `${value}` };
}

function change(word: &mut Word): void {
    match (word) { Plain(text) | Pair(_, text) => text.push("!"), Number(n) => { *n += 1; }, Quoted(_) => {} }
}

test "names in alternatives of references and values" {
    assert(measure(&Shape.Square(3.0)) == 9.0 && measure(&Shape.Cube(2.0)) == 4.0 && measure(&Shape.Circle(0.5)) == 0.5);
    assert(measure(&Shape.Rect(7.0, 1.0)) == 7.0 && measure(&Shape.Nothing) == 0.0);
    let words = Vector.of([Word.Plain(`a`), Word.Quoted(`b`), Word.Pair(`c`, `d`), Word.Number(4)]);
    for (const word of &mut words) { change(word); }
    assert(words[2] is Pair("c", "d!"));
    assert(words.intoIterator().map(textOf).join(" ") == "a! b c 5");
}

test "alternatives inside of other patterns" {
    const second = (pair: (i32, (i32, i32))): i32 => match (pair) { (1, (x, 3) | (3, x)) => x, (_, (x, y)) => x * 10 + y };
    assert(second((1, (2, 3))) == 2 && second((1, (3, 7))) == 7 && second((1, (4, 5))) == 45 && second((2, (3, 3))) == 33);
    const either = (a: i32 | null, b: i32 | null): i32 => match ((a, b)) { (Some(x), _) | (None, Some(x)) => x, _ => 0 };
    assert(either(4, 5) == 4 && either(null, 5) == 5 && either(null, null) == 0);
    const edge = (list: []i32): i32 => match (list) { [x, 1, ..] | [.., 6, x] => *x, _ => -1 };
    assert(edge([5, 1]) == 5 && edge([1, 6, 9]) == 9 && edge([]) == -1);
    const flat = (size: Size): i32 => match (size) { { width: 0, height: side } | { width: side, height: 0 } => side, _ => -1 };
    assert(flat(Size { width: 0, height: 4 }) == 4 && flat(Size { width: 3, height: 0 }) == 3 && flat(Size { width: 1, height: 1 }) == -1);
}

test "a condition behind alternatives" {
    // The first alternative that matches gives the names, and only once.
    const big = (pair: (i32 | null, i32)): i32 => match (pair) { (Some(x), _) | (_, x) if (x > 3) => x, _ => 0 };
    assert(big((1, 5)) == 0 && big((7, 5)) == 7 && big((null, 5)) == 5 && big((null, 1)) == 0);
    const shape = Shape.Cube(4.0);
    let seen = 0.0;
    if (&shape is Square(side) | Cube(side) && *side > 3.0) { seen = *side; }
    assert(seen == 4.0);
    if (!(&shape is Square(side) | Cube(side))) { return; }
    assert(*side == 4.0);
}

test "alternatives take a value out and destroy the rest" {
    {
        match (Holder.Right(Counted { name: `r` })) { Left(it) | Right(it) => assert(it.name == "r"), Both(one, _) => assert(one.name == "") }
        const both = Holder.Both(Counted { name: `1` }, Counted { name: `2` });
        if (both is Left(it) | Both(_, it) && it.name == "2") { assert(unsafe { destroyed } == 1); } else { assert(false); }
        const left = Holder.Left(Counted { name: `q` });
        if (left is Left(it) | Right(it) && it.name == "never") { assert(false); }
    }
    assert(unsafe { destroyed } == 4);
}
