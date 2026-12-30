// Kernels give the same results on graphics cards and on threads. Without a
// graphics card, both sides of these tests run on the processor.
import { Atomic } from "std/sync";

struct Point {
    x: f32;
    y: f32;
    tag: u8;
    pair: (i16, bool);
}

const WEIGHTS: [f32; 4] = [0.5, 0.25, 0.125, 2.0];
const COUNT = 5000 as usize;

enum Shape { Dot, Circle(radius: f32), Box(width: f32, height: f32) }

function area(shape: Shape): f32 {
    return match (shape) {
        Dot => 0.0,
        Circle(r) => r * r * 3.0,
        Box(w, h) => w * h,
    };
}

function longest(points: []Point, from: usize): f32 {
    let best: f32 = 0.0;
    for (const i of from..(from + 3).min(points.length)) {
        const p = &points[i];
        best = best.max((p.x * p.x + p.y * p.y).sqrt());
    }
    return best;
}

function advance(point: &mut Point, by: f32): void {
    point.x += by;
    point.pair.0 -= 1;
}

kernel integers(index: usize, out: []mut i64, small: []i8, wide: []i64): void {
    const s = small[index % small.length];
    const w = wide[index % wide.length];
    let sum: i64 = s as i64 * 3 - index as i64;
    sum += w / 7 + w % 13 + (w >> 3) - (w & 0xFF) + (s as i64 << 5);
    sum = sum.wrappingMul(w).wrappingAdd(index as i64);
    sum ^= (~s) as i64;
    sum += (index as u32).leadingZeros() as i64 + (index as u16).countOnes() as i64 + (index as u64 + 1).trailingZeros() as i64;
    const checked = ((index % 256) as u8).checkedAdd(200);
    sum = sum.wrappingAdd(checked == null ? -1 : checked! as i64);
    out[index] = sum;
}

kernel floats(index: usize, out: []mut f32, points: []Point, factor: f32): void {
    let total: f32 = longest(points, index) * factor;
    for (const n of 0..WEIGHTS.length) { total += WEIGHTS[n]; }
    const shape = index % 3 == 0 ? Shape.Dot : index % 3 == 1 ? Shape.Circle(factor) : Shape.Box(factor, index as f32);
    let own = points[index];
    advance(&mut own, 1.5);
    total += area(shape) + own.x + own.pair.0 as f32;
    out[index] = total.floor() + (index as f32 / 3.0);
}

kernel move<T extends Copy>(index: usize, out: []mut T, from: []T): void {
    out[index] = from[from.length - 1 - index];
}

kernel counting(index: usize, counts: []Atomic<u32>, bytes: []u8): void {
    counts[(bytes[index] % 16) as usize].add(1);
}

function points(): Vector<Point> {
    let out = Vector<Point>.new();
    for (const i of 0..COUNT) { out.push(Point { x: i as f32 * 0.5, y: 3.0 - i as f32, tag: (i % 200) as u8, pair: ((i % 1000) as i16, i % 2 == 0) }); }
    return out;
}

test "kernels compute with integers like the processor" {
    const small: [i8; 6] = [-128, 127, 0, -1, 5, 77];
    const wide: [i64; 5] = [-9000000000000000000, 9000000000000000000, 1, -13, 123456789012];
    let (left, right) = (Vector<i64>.new(), Vector<i64>.new());
    left.resize(COUNT, 0);
    right.resize(COUNT, 0);
    integers.dispatch(COUNT, &mut left, &small, &wide);
    for (const i of 0..COUNT) { integers(i, &mut right, &small, &wide); }
    for (const i of 0..COUNT) { assert(left[i] == right[i]); }
}

test "kernels compute with structs, enums, and references" {
    const points = points();
    let (left, right) = (Vector<f32>.new(), Vector<f32>.new());
    left.resize(COUNT, 0.0);
    right.resize(COUNT, 0.0);
    floats.dispatch(COUNT, &mut left, &points, 1.25);
    for (const i of 0..COUNT) { floats(i, &mut right, &points, 1.25); }
    for (const i of 0..COUNT) { assert(left[i] == right[i]); }
}

test "generic kernels move values of any plain type" {
    const from = points();
    let to = points();
    move.dispatch(COUNT, &mut to, &from);
    for (const i of 0..COUNT) { assert(to[i].tag == from[COUNT - 1 - i].tag && to[i].pair.1 == from[COUNT - 1 - i].pair.1); }
    let bytes = Vector<u8>.new();
    for (const i of 0..COUNT) { bytes.push((i % 256) as u8); }
    let turned = bytes.clone();
    move.dispatch(COUNT, &mut turned, &bytes);
    for (const i of 0..COUNT) { assert(turned[i] == bytes[COUNT - 1 - i]); }
}

test "kernels share atomic numbers" {
    let bytes = Vector<u8>.new();
    for (const i of 0..COUNT) { bytes.push((i * 7 % 256) as u8); }
    let counts = Vector<Atomic<u32>>.new();
    for (const _ of 0..16) { counts.push(Atomic<u32>.new(0)); }
    counting.dispatch(COUNT, &counts, &bytes);
    let total: u32 = 0;
    for (const count of &counts) { total += count.load(); }
    assert(total == COUNT as u32);
    assert(counts[3].load() > 200);
}

test "few and no calls work" {
    let out: [u8; 3] = [0, 0, 0];
    move.dispatch(3, &mut out, &[1 as u8, 2, 3]);
    assert(out[0] == 3 && out[2] == 1);
    move.dispatch(0, &mut out, &[9 as u8]);
    assert(out[0] == 3);
}
