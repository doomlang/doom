// Work on several numbers at once, as programs for pictures and sound do.

function sumOfProducts(a: []f32, b: []f32): f32 {
    let total = simd<f32, 4>.splat(0.0);
    for (let i: usize = 0; i + 4 <= a.length; i += 4) { total += simd<f32, 4>.load(a[i..]) * simd<f32, 4>.load(b[i..]); }
    return total.sum();
}

// How many numbers are between two others.
function countBetween(list: []i32, low: i32, high: i32): i64 {
    let count = simd<i32, 4>.splat(0);
    const (least, most) = (simd<i32, 4>.splat(low), simd<i32, 4>.splat(high));
    for (let i: usize = 0; i + 4 <= list.length; i += 4) {
        const part = simd<i32, 4>.load(list[i..]);
        const isInside = part.atLeast(least).and(part.lessThan(most));
        count += isInside.select(simd<i32, 4>.splat(1), simd<i32, 4>.splat(0));
    }
    return count.sum() as i64;
}

function main(): void {
    let (a, b, list) = (Vector<f32>.new(), Vector<f32>.new(), Vector<i32>.new());
    for (const i of 0..4096) {
        a.push((i % 7) as f32);
        b.push((i % 5) as f32);
        list.push(i * 37 % 1000);
    }
    let (total, count) = (0.0 as f32, 0 as i64);
    for (const round of 0..20000) {
        total = total * 0.5 + sumOfProducts(&a, &b);
        count += countBetween(&list, round % 500, 700);
    }
    println(`${total} ${count}`);
}
