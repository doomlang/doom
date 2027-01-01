// Code that is easy to get wrong when a compiler makes it faster.
import { volatileRead } from "std/core/intrinsics";

function hide<T>(value: T): T {
    let values = Vector.of([value]);
    return values.pop()!;
}

test "the smallest number becomes a float" {
    const least: i64 = -9223372036854775808;
    assert(least as f64 == -9223372036854775808.0);
    assert(hide(least) as f64 == least as f64);
}

test "comparisons next to the limits of a type" {
    let count = 0;
    for (const value of [0 as u64, 1, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF]) {
        if (*value > 0xFFFFFFFFFFFFFFFE) { count += 1; }
        if (*value <= 0xFFFFFFFFFFFFFFFF) { count += 10; }
        if (*value < 1) { count += 100; }
    }
    assert(count == 141);
}

enum Kind { Word, Number, End }

struct Names { numbers: Map<u32, Kind>; words: Vector<String>; }

function kindOf(names: &Names, symbol: u32): Kind {
    const kind = names.numbers.get(&symbol);
    return kind == null ? Kind.End : *kind!;
}

test "a choice behind a branch" {
    let names = Names { numbers: Map.new(), words: Vector.new() };
    for (const n of 0..20 as u32) { names.numbers.set(n * 3, n % 2 == 0 ? Kind.Word : Kind.Number); }
    let text = String.new();
    for (const n of 0..12 as u32) {
        text.push(match (kindOf(&names, n)) { Word => "w", Number => "n", End => "-" });
    }
    assert(text == "w--n--w--n--");
}

// Flip the front of a list until the first number is 1.
function flips(start: []i32): i32 {
    let list = Vector.from(start);
    let count = 0;
    while (list[0] != 1) {
        let (low, high) = (0 as usize, list[0] as usize - 1);
        while (low < high) {
            const other = list[low];
            list[low] = list[high];
            list[high] = other;
            low += 1;
            high -= 1;
        }
        count += 1;
    }
    return count;
}

test "loops that change what they test" {
    assert(flips([1, 2, 3]) == 0);
    assert(flips([3, 1, 2]) == 2);
    assert(flips([3, 1, 4, 5, 2]) == 7);
}

test "shifts by constants" {
    const value = hide(0x123456789ABCDEF0 as u64);
    assert(value << 60 == 0);
    assert(value >> 60 == 1);
    assert((value & 0xFFFF) as u32 << 16 == 0xDEF00000);
}

test "a volatile read sees the value of a variable" {
    const seen = (value: i64): i64 => unsafe { volatileRead(&value as *const i64) };
    assert(seen(7) == 7 && seen(-3) == -3);
}
