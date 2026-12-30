import { Mask } from "std/simd";

struct Point {
    x: f32;
}

const COUNT = 4;

function lanes(
    _a: simd<f32, 3>, //! a vector has 2, 4, 8, 16, 32, or 64 lanes
    _b: simd<bool, 4>, //! bool cannot be the lane type of a vector
    _c: simd<Point, COUNT>, //! Point cannot be the lane type of a vector
    _d: simd<u128, 2>, //! u128 cannot be the lane type of a vector
): void {}

function operators(a: simd<i32, 4>, b: simd<f32, 4>, mask: Mask<simd<i32, 4>>): void {
    const _mixed = a + b; //! operator '+' needs operands of one type, found simd<i32, 4> and simd<f32, 4>
    const _single = a + 1; //! expected simd<i32, 4>, found i32
    const _quotient = a / a; //! operator '/' does not accept simd<i32, 4>
    const _rest = b % b; //! operator '%' does not accept simd<f32, 4>
    const _bits = b & b; //! operator '&' does not accept simd<f32, 4>
    const _negative = -simd<u8, 8>.splat(1); //! operator '-' does not accept simd<u8, 8>
    const _chosen = mask.select(b, a); //! expected simd<i32, 4>, found simd<f32, 4>
    const _less = a < a; //! simd<i32, 4> does not implement Ordered
}
