// Sorting against properties that every result has.
import { Random } from "std/random";
import { maxValue, minValue } from "std/core/intrinsics";

function check<T extends Ordered & Clone>(items: &Vector<T>): void {
    let sorted = items.clone();
    sorted.sort();
    for (const i of 1..sorted.length) { assert(sorted[i - 1].compare(&sorted[i]) <= 0, "order"); }
    // The comparison sort has the same elements in the same order.
    let other = items.clone();
    other.sortBy((left, right) => left.compare(right));
    assert(sorted.length == items.length && sorted.length == other.length);
    for (const i of 0..sorted.length) { assert(sorted[i].compare(&other[i]) == 0, "elements"); }
}

test "integers of all kinds" {
    let random = Random.seeded(3);
    for (const count of [0, 1, 2, 15, 16, 17, 100, 511, 512, 513, 3000, 20000]) {
        for (const shift of [0, 20, 48, 60]) {
            let (a, b, c) = (Vector<u64>.new(), Vector<i64>.new(), Vector<usize>.new());
            let (d, e, f) = (Vector<u32>.new(), Vector<i32>.new(), Vector<i8>.new());
            for (const _ of 0..*count) {
                const value = random.next() >> *shift;
                a.push(value);
                b.push(((random.next() >> 1) as i64 - 4611686018427387904) >> *shift);
                c.push((value & maxValue<usize>() as u64) as usize);
                d.push((value & 0xFFFFFFFF) as u32);
                e.push(((random.next() >> 32) as i64 - 2147483648) as i32);
                f.push(((value % 256) as i32 - 128) as i8);
            }
            check(&a);
            check(&b);
            check(&c);
            check(&d);
            check(&e);
            check(&f);
        }
    }
    let ends = Vector<i64>.new();
    for (const i of 0..600) { ends.push(i % 3 == 0 ? minValue<i64>() : i % 3 == 1 ? maxValue<i64>() : 0); }
    check(&ends);
}

test "equal elements keep their order" {
    let random = Random.seeded(4);
    let items = Vector<(u64, usize, String)>.new();
    for (const i of 0 as usize..5000) { items.push((random.below(40), i, `text ${i}`)); }
    items.sortBy((left, right) => left.0.compare(&right.0));
    for (const i of 1..items.length) {
        const (left, right) = (&items[i - 1], &items[i]);
        assert(left.0 < right.0 || left.0 == right.0 && left.1 < right.1);
        assert(right.2 == `text ${right.1}`);
    }
}

test "text in order" {
    let random = Random.seeded(5);
    let items = Vector<String>.new();
    for (const _ of 0..3000) { items.push(`${random.below(1000)}`); }
    check(&items);
}

test "sorting while compiling" {
    const FIRST: i32 = comptime {
        let items = Vector<i32>.new();
        for (const i of 0..700) { items.push((i * 7919) % 701 - 350); }
        items.sort();
        items[0]
    };
    assert(FIRST == -350);
}
