// A library for C programs.
enum Mode { Fast, Slow }

@repr("C")
struct Point {
    x: f64;
    y: f64;
    tags: [u8; 4];
}

extern "C" union Bits {
    whole: u32;
    part: f32;
}

const OFFSETS = [1.0, 2.0].map((x) => x * 0.5);

export extern "C" function point_add(left: Point, right: *const Point): Point {
    return Point { x: left.x + unsafe { right.x }, y: left.y + OFFSETS[1], tags: left.tags };
}

export extern "C" function apply(change: extern "C" (c_int) => c_int, mode: Mode): c_int {
    const value = match (mode) { Fast => 1, Slow => 2 };
    return unsafe { change(value) };
}

export extern "C" function whole_bits(bits: Bits): u32 {
    return unsafe { bits.whole };
}
