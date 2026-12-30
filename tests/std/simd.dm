import { Mask } from "std/simd";

const LANES = 4;

test "lanes compute together" {
    const a = simd<f32, 4>.from([1.0, 2.0, 3.0, 4.0]);
    const b = simd<f32, LANES>.splat(2.0);
    assert(a + b == simd<f32, 4>.from([3.0, 4.0, 5.0, 6.0]));
    assert(a - b == simd<f32, 4>.from([-1.0, 0.0, 1.0, 2.0]));
    assert(a * b == simd<f32, 4>.from([2.0, 4.0, 6.0, 8.0]));
    assert(a / b == simd<f32, 4>.from([0.5, 1.0, 1.5, 2.0]));
    assert(-a == simd<f32, 4>.from([-1.0, -2.0, -3.0, -4.0]));
    assert(a != b);
    assert(a.sum() == 10.0);
    assert(a.dot(b) == 20.0);
    assert((a * a).sqrt() == a);
    assert((-a).abs() == a);
    let total = a;
    total += b;
    total *= b;
    assert(`${total}` == "[6.0, 8.0, 10.0, 12.0]");
}

test "integer lanes wrap around" {
    const a = simd<u8, 16>.splat(250);
    assert((a + simd<u8, 16>.splat(10)).lane(15) == 4);
    const b = simd<i32, 4>.from([1, -2, 3, -4]);
    assert((b ^ ~b) == simd<i32, 4>.splat(-1));
    assert((b & simd<i32, 4>.splat(1)) == simd<i32, 4>.from([1, 0, 1, 0]));
    assert((b | simd<i32, 4>.splat(1)) == simd<i32, 4>.from([1, -1, 3, -3]));
    assert(b.shiftLeft(2) == simd<i32, 4>.from([4, -8, 12, -16]));
    assert(b.shiftRight(1) == simd<i32, 4>.from([0, -1, 1, -2]));
    assert(simd<u32, 2>.splat(0x80000000).shiftRight(31).lane(1) == 1);
    assert(simd<i32, 4>.splat(2147483647).wrappingSum() == -4);
    assert(b.minLane() == -4 && b.maxLane() == 3);
}

test "comparisons choose lanes" {
    const a = simd<i16, 8>.from([1, 8, 3, 6, 5, 4, 7, 2]);
    const limit = simd<i16, 8>.splat(4);
    const small: Mask<simd<i16, 8>> = a.lessThan(limit);
    assert(small.any() && !small.all());
    assert(small.count() == 3);
    assert(small.first() == 0);
    assert(small.not().first() == 1);
    assert(small.lane(2) && !small.lane(3));
    assert(small.select(a, limit) == a.min(limit));
    assert(a.max(limit) == a.clamp(limit, simd<i16, 8>.splat(100)));
    assert(a.atMost(limit).count() == 4 && a.atLeast(limit).count() == 5);
    assert(a.greaterThan(limit).or(a.equalTo(limit)).count() == 5);
    assert(!a.greaterThan(limit).and(small).any());
    assert(a.equalTo(a).all());
    assert(!simd<u8, 2>.splat(1).equalTo(simd<u8, 2>.splat(2)).any());
    const missing = simd<f64, 2>.splat(0.0) / simd<f64, 2>.splat(0.0);
    assert(missing != missing);
}

test "vectors read and write slices" {
    let numbers = Vector<f64>.new();
    for (const i of 0..10) { numbers.push(i as f64); }
    const values = numbers.asMutSlice();
    // Vectors may start at any element.
    const part = simd<f64, 4>.load(values[1..]);
    assert(part.lane(3) == 4.0);
    part.reverse().store(&mut values[5..]);
    assert(values == [0.0, 1.0, 2.0, 3.0, 4.0, 4.0, 3.0, 2.0, 1.0, 9.0]);
    assert(part.withLane(0, 9.0).lane(0) == 9.0);
}

test "vectors convert and live in other types" {
    const whole = simd<i32, 4>.from([1, 2, -3, 4]);
    const real = whole.convert<simd<f32, 4>, f32>();
    assert(real / simd<f32, 4>.splat(2.0) == simd<f32, 4>.from([0.5, 1.0, -1.5, 2.0]));
    let items = Vector<(u8, simd<f32, 4>)>.new();
    for (const i of 0..5) { items.push((i as u8, simd<f32, 4>.splat(i as f32))); }
    assert(items[4].1.sum() == 16.0);
    const shift = simd<f32, 4>.splat(1.0);
    const moved = items.iterate().map(move (item) => (item.1 + shift).lane(0)).collect();
    assert(moved == [1.0, 2.0, 3.0, 4.0, 5.0]);
}

function total<V extends Simd<T>, T>(items: []T): T {
    let sum = V.splat(0);
    let at: usize = 0;
    while (at + V.laneCount() <= items.length) {
        sum += V.load(items[at..]);
        at += V.laneCount();
    }
    let result = sum.sum();
    for (const item of items[at..]) { result += *item; }
    return result;
}

test "functions work with any vector" {
    const items = Vector<i64>.from([1, 2, 3, 4, 5, 6, 7]);
    assert(total<simd<i64, 2>, i64>(&items) == 28);
    assert(total<simd<i64, 4>, i64>(&items) == 28);
}
