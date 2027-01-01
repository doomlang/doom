// Type parameters that stand for numbers.
import { assertEqual, assertText } from "std/testing";

const SIDE = 2;

struct Matrix<T, const ROWS: usize, const COLUMNS: usize> implements Clone, Equal, Display {
    cells: [[T; COLUMNS]; ROWS];

    function filled(value: T): Matrix<T, ROWS, COLUMNS> {
        return Matrix { cells: [[value; COLUMNS]; ROWS] };
    }

    function size(): usize { return ROWS * COLUMNS; }

    function transpose(self: &Self): Matrix<T, COLUMNS, ROWS> {
        let out = Matrix<T, COLUMNS, ROWS>.filled(self.cells[0][0]);
        for (const r of 0..ROWS) {
            for (const c of 0..COLUMNS) { out.cells[c][r] = self.cells[r][c]; }
        }
        return out;
    }

    function times<const OTHER: usize>(self: &Self, right: &Matrix<T, COLUMNS, OTHER>): Matrix<T, ROWS, OTHER> {
        let out = Matrix<T, ROWS, OTHER>.filled(self.cells[0][0] - self.cells[0][0]);
        for (const r of 0..ROWS) {
            for (const c of 0..OTHER) {
                for (const k of 0..COLUMNS) { out.cells[r][c] += self.cells[r][k] * right.cells[k][c]; }
            }
        }
        return out;
    }
}

// Only for square matrices.
extend<T, const N: usize> Matrix<T, N, N> {
    function trace(self: &Self): T {
        let sum = self.cells[0][0];
        for (const i of 1..N) { sum += self.cells[i][i]; }
        return sum;
    }
}

test "types with numbers" {
    const m = Matrix<i32, 2, 3> { cells: [[1, 2, 3], [4, 5, 6]] };
    const square = m.times(&m.transpose());
    assertText(square.toString(), "Matrix { cells: [[14, 32], [32, 77]] }");
    assertEqual(square.trace(), 91);
    assertEqual(Matrix<u8, 4, SIDE>.size(), 8);
    assert(m == m.clone());
}

function total<const N: usize>(items: [i32; N]): i32 {
    let sum = N as i32;
    for (const item of items) { sum += item; }
    return sum;
}

function joined<T, const A: usize, const B: usize>(left: [T; A], right: [T; B]): [T; A + B] {
    let out: [T; A + B] = [left[0]; A + B];
    for (const i of 0..A) { out[i] = left[i]; }
    for (const i of 0..B) { out[A + i] = right[i]; }
    return out;
}

function lanes<const N: usize>(vector: simd<f32, N>): usize { return N; }

function apply<const N: usize>(change: ([i32; N]) => i32): i32 { return change([1; N]); }

test "functions infer numbers" {
    assertEqual(total([1, 2, 3]), 9);
    assertEqual(total<4>([1, 2, 3, 4]), 14);
    assertEqual(joined([1, 2], [3]), [1, 2, 3]);
    assertEqual(lanes(simd<f32, 8>.splat(1.0)), 8);
    assertEqual(apply((items: [i32; 5]) => items[0] + items.length as i32), 6);
}

struct Ring<T, const CAPACITY: usize> {
    items: [T | null; CAPACITY];
}

function grow<const N: usize>(from: Ring<i32, N>): Ring<i32, { N * 2 }> {
    return Ring<i32, { N * 2 }> { items: [from.items[0]; N * 2] };
}

test "computed numbers" {
    assertEqual(grow(Ring<i32, SIDE> { items: [7, null] }).items.length, 4);
}

interface Shape<const N: usize> {
    function corners(self: &Self): [i32; N];
}

struct Triangle {}

extend Triangle implements Shape<3> {
    function corners(self: &Triangle): [i32; 3] { return [1, 2, 3]; }
}

function sumOf<S extends Shape<N>, const N: usize>(shape: &S): i32 { return total(shape.corners()); }

test "interfaces with numbers" {
    assertEqual(sumOf(&Triangle {}), 9);
}

const N = 4;

struct Fixed<const N: usize> {
    bytes: [u8; N];
    length: usize;

    function new(): Fixed<N> { return Fixed { bytes: [0; N], length: 0 }; }

    function push(self: &mut Fixed<N>, byte: u8): bool {
        if (self.length == N) { return false; }
        self.bytes[self.length] = byte;
        self.length += 1;
        return true;
    }
}

function twice<const N: usize>(): usize { return comptime { N * 2 }; }

test "numbers hide constants with the same name" {
    let small = Fixed<2>.new();
    assert(small.push(1) && small.push(2) && !small.push(3));
    const large: Fixed<N> = Fixed.new();
    assertEqual(large.bytes.length, 4);
    assertEqual(twice<21>(), 42);
}

interface Score { function score(self: &Self): i32; }

extend void implements Score { function score(self: &void): i32 { return 1; } }

// Bounds for another interface, which says nothing about this one.
extend<T extends Digits> T implements Score { function score(self: &T): i32 { return self.digits(); } }

interface Digits { function digits(self: &Self): i32; }

extend i32 implements Digits { function digits(self: &i32): i32 { return `${self}`.length as i32; } }

extend<T extends Score, E extends Display> Result<T, E> implements Score {
    function score(self: &Result<T, E>): i32 {
        return match (self) { Ok(value) => value.score() + 10, Err(error) => -(`${error}`.length as i32) };
    }
}

function scoreOf<R extends Score>(run: () => R): i32 {
    const result = run();
    return result.score();
}

test "extensions for all types with bounds" {
    assertEqual(scoreOf(() => 1234), 4);
    assertEqual(scoreOf((): Result<i32, str> => Ok(123)), 13);
    assertEqual(scoreOf((): Result<i32, str> => Err("no")), -2);
}

test "functions without a value as an argument" {
    let calls = 0;
    assertEqual(scoreOf(() => { calls += 1; }), 1);
    assertEqual(scoreOf((): Result<void, str> => Ok()), 11);
    assertEqual(calls, 1);
}

struct Pixel { x: i32; }
enum Shade { Dark, Light }
struct Named { name: String; }

function duplicate<T extends Clone>(value: &T): T { return value.clone(); }

test "values that are copied anyway count as Clone" {
    const pixels = Vector.from([Pixel { x: 1 }, Pixel { x: 2 }]);
    assert(pixels.filter((pixel) => pixel.x > 1).length == 1);
    assert(pixels.clone()[1].clone().x == 2 && duplicate(&pixels[0]).x == 1);
    assert([Shade.Dark, Shade.Light].filter((shade) => shade is Dark).length == 1);
    const named = Named { name: "a".toString() };
    const views = Vector.from([&named, &named]);
    assert(views.filter((view) => view.name == "a").length == 2);
}

function unchanged<T>(value: T): T { return value; }
function larger<T extends Ordered>(a: T, b: T): T { return a < b ? b : a; }
function orNothing<T>(value: T, isThere: bool): T | null { return isThere ? Some(value) : null; }

test "the result decides the type of numbers" {
    const big: u64 = unchanged(5000000000);
    const list: [u32; 2] = [unchanged(1), unchanged(4000000000)];
    const price: f64 = larger(1, 2);
    const small: u8 | null = Some(unchanged(3));
    let size: usize = 0;
    size = larger(3, 4);
    size += unchanged(1);
    const all: Vector<u16> = Vector.from([unchanged(1)]);
    const sum: i64 = [1 as i64, 2].iterate().reduce(0, (sum, item) => sum + *item);
    const maybe: u16 | null = orNothing(7, true);
    assert(big == 5000000000 && list[1] == 4000000000 && price == 2.0 && small == Some(3) && size == 5 && all[0] == 1 && sum == 3 && maybe == Some(7));
    // An argument with a type comes first.
    const wide: i64 = larger(1, 2 as i64);
    assert(wide == 2 && unchanged(1) == 1);
}
