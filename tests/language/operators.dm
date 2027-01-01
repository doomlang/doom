// Operators of own types.
import { BigInt } from "std/bigint";
import { Duration } from "std/time";

struct Vector2 implements Add, Copy, Display, Equal, Multiply, Negate, Scale<f64>, Subtract {
    x: f64;
    y: f64;

    function add(self: &Vector2, other: &Vector2): Vector2 { return at(self.x + other.x, self.y + other.y); }
    function subtract(self: &Vector2, other: &Vector2): Vector2 { return *self + -*other; }
    function multiply(self: &Vector2, other: &Vector2): Vector2 { return at(self.x * other.x, self.y * other.y); }
    function negate(self: &Vector2): Vector2 { return at(-self.x, -self.y); }
    function scale(self: &Vector2, factor: f64): Vector2 { return at(self.x * factor, self.y * factor); }
}

function at(x: f64, y: f64): Vector2 { return Vector2 { x: x, y: y }; }

test "operators call methods" {
    const (a, b) = (at(1.0, 2.0), at(3.0, 4.0));
    assert(a + b * 2.0 - -a == at(8.0, 12.0));
    assert(a * b == at(3.0, 8.0) && 2 * a == at(2.0, 4.0) && a * 2 == 2.0 * a);
    const half = 0.5;
    assert(half * a == at(0.5, 1.0) && &a + &b == at(4.0, 6.0));
    let sum = a;
    sum += b;
    sum *= 2;
    sum *= b;
    sum -= a;
    sum *= half;
    assert(sum == at(11.5, 23.0));
    let list = [a, b];
    list[0] += list[1];
    assert(list[0] == at(4.0, 6.0));
}

struct Text implements Add {
    value: String;

    function add(self: &Text, other: &Text): Text { return Text { value: `${self.value}${other.value}` }; }
}

test "operators with values that own memory" {
    let text = Text { value: "a".toString() };
    text += Text { value: "b".toString() };
    text = text + text;
    assert(text.value == "abab");
}

struct Matrix<const N: usize> implements Add, Copy, Equal, Multiply {
    rows: [[i64; N]; N];

    function add(self: &Matrix<N>, other: &Matrix<N>): Matrix<N> {
        let out = *self;
        for (const y of 0..N) { for (const x of 0..N) { out.rows[y][x] += other.rows[y][x]; } }
        return out;
    }

    function multiply(self: &Matrix<N>, other: &Matrix<N>): Matrix<N> {
        let out = Matrix<N> { rows: [[0; N]; N] };
        for (const y of 0..N) { for (const x of 0..N) { for (const i of 0..N) { out.rows[y][x] += self.rows[y][i] * other.rows[i][x]; } } }
        return out;
    }
}

const STEP = Matrix<2> { rows: [[1, 1], [1, 0]] } * Matrix<2> { rows: [[1, 1], [1, 0]] };

function sum<T extends Add & Copy>(items: []T, zero: T): T {
    let total = zero;
    for (const item of items) { total += *item; }
    return total;
}

function power<T extends Copy & Multiply>(base: T, count: u32): T {
    let result = base;
    for (const _ of 1..count) { result = result * base; }
    return result;
}

test "operators in generic code" {
    assert(sum([1, 2, 3], 0) == 6 && sum([0.5, 0.25], 0.0) == 0.75);
    assert(sum([at(1.0, 2.0), at(3.0, 4.0)], at(0.0, 0.0)) == at(4.0, 6.0));
    assert(power(3, 4) == 81 && power(Matrix<2> { rows: [[1, 1], [1, 0]] }, 10).rows[0][1] == 55);
    assert(STEP.rows == [[2, 1], [1, 1]]);
}

test "operators of the library" {
    const big = BigInt.from(10).pow(30);
    assert(big * big / big == big && (big + BigInt.from(7)) % big == BigInt.from(7) && -big - big == BigInt.from(-2) * big);
    const second = Duration.fromSeconds(1);
    assert(second * 2 + second == Duration.fromSeconds(3) && -second < second - second);
}

test "comparisons that look like type arguments" {
    const (a, b, c) = (3, 5, 1);
    const list = [9, 2];
    assert(((a) < (b > (c) ? 4 : 2)) && (a) < (list[0] > (c) ? 4 : 2) && !(a < (list[1] > (4) ? 4 : 2)));
    assert(a < b && b > (c) && a < b * c && b > (c) && !(a < c && b > (c)));
    assert(a < (((b) > (c as i32) ? b : c)) && !(a < (((b) > (9 as i32) ? b : c))));
}
