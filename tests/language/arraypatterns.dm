// Patterns that take arrays apart.
import { Cell, Rc } from "std/box";
import { assertText } from "std/testing";

struct Line { ends: [String; 2]; width: i32; }

struct Token {
    ended: Rc<Cell<i32>>;

    function drop(self: &mut Token): void { self.ended.get().update((count) => { *count += 1; }); }
}

function words(): [String; 3] { return ["a".toString(), "b".toString(), "c".toString()]; }

test "names the elements of a value" {
    const [x, y] = [3, 4];
    assert(x * y == 12);
    const [first, .., last] = [1, 2, 3, 4];
    assert(first == 1 && last == 4);
    let [counter, _] = [1, 2];
    counter += 1;
    assert(counter == 2);
    const [(a, b), (c, d)] = [(1, 2), (3, 4)];
    assert(a + b + c + d == 10);
    const [[e, f], [g, ..]] = [[1, 2], [3, 4]];
    assert(e + f + g == 6);
}

test "moves elements out" {
    const [first, _, last] = words();
    const owned: String = first;
    assertText(&`${owned}${last}`, "ac");
    const { ends: [from, to], width } = Line { ends: ["x".toString(), "y".toString()], width: 2 };
    assertText(&`${from}${to}${width}`, "xy2");
    const all = words();
    const [.., end] = all;
    assertText(&end, "c");
}

test "destroys every element once" {
    const ended = Rc.new(Cell.new(0));
    const token = () => Token { ended: ended.share() };
    {
        const [kept, ..] = [token(), token(), token()];
        assert(ended.get().get() == 0);
        const moved = kept;
        drop(moved);
        assert(ended.get().get() == 1);
    }
    assert(ended.get().get() == 3);
}

test "borrows from a reference" {
    let pair = ["a".toString(), "b".toString()];
    const [left, right] = &pair;
    assert(left == "a" && right == "b");
    const [one, two] = &mut pair;
    one.push("1");
    two.push("2");
    assertText(&pair[0], "a1");
    assertText(&pair[1], "b2");
    let numbers = [1, 2];
    {
        const [low, high] = &mut numbers;
        *low += 1;
        *high += 1;
    }
    assert(numbers[0] == 2 && numbers[1] == 3);
}

test "works in loops" {
    let sum = 0;
    for (const [a, b] of [[1, 2], [3, 4]]) { sum += *a * *b; }
    assert(sum == 14);
    let text = String.new();
    for (const [a, .., b] of Vector.from([words(), words()]).intoIterator()) { text.push(`${a}${b}`); }
    assertText(&text, "acac");
}

function halves<T>(both: [T; 2]): (T, T) {
    const [left, right] = both;
    return (left, right);
}

test "generic elements" {
    assert(halves([1, 2]).1 == 2);
    assertText(&halves(["a".toString(), "b".toString()]).0, "a");
}
