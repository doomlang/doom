// Names that look like those in generated code.
struct S2 { f0: usize; f1: f32; }
struct S3 { f0: i8; f1: S2; T4: u64; d1: bool; }

function f0(given: S3): S2 { return given.f1; }
function f1(f1: S2, T5: S3): usize { return f1.f0 + T5.f1.f0; }

test "names like those of the compiler" {
    const f2 = S3 { f0: 1, f1: S2 { f0: 2, f1: 0.5 }, T4: 3, d1: true };
    const d1 = f0(f2);
    assert(f1(d1, f2) == 4 && f2.d1 && d1.f1 == 0.5);
}

function same<T>(value: T): T { return value; }

test "comparing the results of generic calls" {
    const point = S2 { f0: 1, f1: 2.0 };
    const limit: bool = point.f0 < (same<usize>(4) > (point.f0) ? 3 : 0 as usize);
    assert(limit && (point.f0 < (same<usize>(4))) == ((1 as usize) < (2)));
}

struct Holder<T> {
    value: T;
}

test "functions as type arguments of calls" {
    const first = Holder<(move () => i32) | null> { value: null };
    const second = Vector.of<move () => i32>([() => 4]);
    const third = Vector.of<move once () => i32>([() => 5]);
    assert(first.value == null && second[0]() == 4 && third.length == 1);
}
