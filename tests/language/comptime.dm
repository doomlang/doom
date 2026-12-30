// Values computed by the compiler.
import { Box } from "std/box";
import { crc32, Sha256 } from "std/hash";
import { multiplyHigh } from "std/core/intrinsics";
import { encode } from "std/hex";

function fibonacci(n: u64): u64 {
    return n < 2 ? n : fibonacci(n - 1) + fibonacci(n - 2);
}

function squares(): [i32; 5] {
    let out: [i32; 5] = [0; 5];
    for (const i of 0..5) { out[i] = (i * i) as i32; }
    return out;
}

enum Shape {
    Empty,
    Circle(radius: f64),
    Named(name: String, size: (i8, u16)),
}

function shapes(): Vector<Shape> {
    let out = Vector<Shape>.new();
    out.push(Shape.Empty);
    out.push(Shape.Circle(1.5));
    out.push(Shape.Named(`shape ${out.length}`, (-3, 500)));
    return out;
}

function table(): Map<String, i32> {
    let out = Map<String, i32>.new();
    for (const word of "one two three four".split(" ")) { out.set(word.toString(), out.length as i32 + 1); }
    return out;
}

function closures(): i32 {
    let total = 0;
    const add = (value: i32): void => { total += value; };
    add(3);
    add(4);
    const captured = String.from("abc");
    const owned = move (extra: i32): i32 => captured.length as i32 + extra;
    return total * 10 + owned(1);
}

interface Area { function area(self: &Self): f64; }
struct Square implements Area {
    side: f64;
    function area(self: &Square): f64 { return self.side * self.side; }
}

function dynamic(): f64 {
    const square = Square { side: 3.0 };
    const shape: &dyn Area = &square;
    return shape.area();
}

struct Counter {
    count: &mut i32;
    function drop(self: &mut Counter): void { *self.count += 1; }
}

function drops(): i32 {
    let count = 0;
    {
        const first = Counter { count: &mut count };
        const boxed = Box.new(first);
        const _kept = (boxed, 1);
    }
    return count;
}

function wraps(): (u8, i8, bool, u32) {
    let sum: u8 = 0;
    const over = (250 as u8).checkedAdd(10) == null;
    sum = (250 as u8).saturatingAdd(10);
    return (sum, -128, over, (1 as u32).rotateRight(1));
}

function digest(text: str): String {
    const bytes = Sha256.digest(text.bytes());
    return encode(&bytes);
}

function crcTable(): [u32; 4] {
    return [crc32("a".bytes()), crc32("b".bytes()), crc32("c".bytes()), crc32("".bytes())];
}

comptime const FIBONACCI = fibonacci(20);
comptime const SQUARES = squares();
comptime const SHAPES = shapes();
comptime const TABLE = table();
comptime const CLOSURES = closures();
comptime const DYNAMIC = dynamic();
comptime const DROPS = drops();
comptime const WRAPS = wraps();
comptime const DIGEST = digest("doom");
comptime const FLOATS = [(2.0).sqrt(), 0.1 + 0.2, 1.0 / 0.0, -1.5e300];
comptime const SINGLE: f32 = 0.1 as f32 * 3.0;
comptime const TEXT: str = "constant";
comptime const PART = TEXT[2..5];
comptime const NOTHING: String | null = null;
comptime const BLOCK = comptime {
    let sum = 0;
    for (const i of 1..=10) { sum += i; }
    sum
};
const LENGTH = comptime fibonacci(6) as usize;

test "numbers and arrays" {
    assert(FIBONACCI == 6765, "recursion");
    assert(SQUARES[4] == 16 && SQUARES.length == 5, "arrays");
    assert(CLOSURES == 74, `${CLOSURES}`);
    assert(DYNAMIC == 9.0, "dynamic calls");
    assert(DROPS == 1, `${DROPS}`);
    const (sum, low, over, turned) = WRAPS;
    assert(sum == 255 && low == -128 && over && turned == 0x80000000, "integers");
}

test "results equal those at run time" {
    assert(FIBONACCI == fibonacci(20), "integers");
    assert(DIGEST == digest("doom"), &DIGEST);
    const now = [(2.0).sqrt(), 0.1 + 0.2, 1.0 / 0.0, -1.5e300];
    for (const i of 0..4) { assert(FLOATS[i].toBits() == now[i].toBits(), "floats"); }
    assert(SINGLE.toBits() == (0.1 as f32 * 3.0).toBits(), "single precision");
    comptime const local = fibonacci(10);
    assert(local == 55 && BLOCK == 55, "local constants and blocks");
    assert(comptime crcTable() == crcTable(), "inline expressions");
}

test "owned data becomes static" {
    assert(SHAPES.length == 3, "length");
    const text = match (&SHAPES[2]) {
        Named(name, size) => `${name} ${size.0} ${size.1}`,
        _ => String.new(),
    };
    assert(text == "shape 2 -3 500", &text);
    assert(match (&SHAPES[1]) { Circle(radius) => *radius == 1.5, _ => false }, "payload");
    assert(TABLE.length == 4 && *TABLE.get("three")! == 3 && TABLE.get("five") == null, "map");
    assert(PART == "nst" && NOTHING == null, "text");
}

test "array lengths" {
    const items: [u8; comptime fibonacci(7) as usize] = [1; 13];
    const more: [u8; LENGTH] = [2; 8];
    assert(items.length == 13 && more.length == 8, "lengths");
}

function generic<T>(): usize {
    return comptime sizeOf<T>() * 2;
}

test "generic code" {
    assert(generic<u32>() == 8 && generic<u8>() == 2, "each instance has its own value");
}

enum Wide { Large = 5000000000, Small = -1 }
enum Signed { Below = -5, Above = 7 }
enum Mixed { None, Byte(x: u8), Pair(a: u8, b: i64) }

test "sizes agree with compiled code" {
    assert(comptime sizeOf<Mixed>() == sizeOf<Mixed>() && comptime sizeOf<Signed>() == sizeOf<Signed>());
    assert(comptime sizeOf<(i32 | null, u8)>() == sizeOf<(i32 | null, u8)>());
    assert(comptime sizeOf<[Result<i32, f64>; 3]>() == sizeOf<[Result<i32, f64>; 3]>());
    assert(comptime alignOf<Mixed>() == alignOf<Mixed>() && comptime sizeOf<Wide>() == 8);
    const signs = comptime [Signed.Below as i64, Signed.Above as i64, Wide.Small as i64, Wide.Large as i64];
    assert(signs == [-5, 7, -1, 5000000000]);
    const mixed = comptime [Mixed.Pair(1, 2), Mixed.Byte(3), Mixed.None];
    assert(match (&mixed[0]) { Pair(a, b) => *a == 1 && *b == 2, _ => false });
}

test "products of 128 bits" {
    const high = comptime { multiplyHigh(0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF) };
    assert(high == 0xFFFFFFFFFFFFFFFE && multiplyHigh(1 << 40, 1 << 30) == 64);
}

test "maps at compile time" {
    const total = comptime {
        let seen = Map<str, i32>.new();
        for (const word of ["a", "bcde", "a", "a long word with many letters"]) { *seen.getOrSet(word, 0) += 1; }
        seen.length as i32 * 10 + *seen.get("a")!
    };
    assert(total == 32);
}

struct Level { name: str; points: i32; }

const PAIRS: [](str, i32) = [("a", 1), ("b", -2)];
const LEVELS: []Level = [Level { name: "easy", points: 1 }, Level { name: "hard", points: 5 }];

test "constant lists of tuples and structs" {
    assert(PAIRS[1].1 == -2 && LEVELS[1].name == "hard");
    let sum = 0;
    for (const (_, value) of PAIRS) { sum += *value; }
    for (const level of LEVELS) { sum += level.points; }
    assert(sum == 5);
}
