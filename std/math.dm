// Mathematical constants and helpers. Functions such as `sqrt` and `sin`
// are methods of f64.
import { bitCast } from "./core/intrinsics.dm";

export const PI = 3.141592653589793;
export const TAU = 6.283185307179586;
export const E = 2.718281828459045;
export const SQRT2 = 1.4142135623730951;
export const LN2 = 0.6931471805599453;
export const LN10 = 2.302585092994046;

export function infinity(): f64 {
    return unsafe { bitCast<u64, f64>(0x7FF0000000000000) };
}

export function notANumber(): f64 {
    return unsafe { bitCast<u64, f64>(0x7FF8000000000000) };
}

export function floatFromBits(bits: u64): f64 {
    return unsafe { bitCast<u64, f64>(bits) };
}

export function radians(degrees: f64): f64 {
    return degrees * PI / 180.0;
}

export function degrees(radians: f64): f64 {
    return radians * 180.0 / PI;
}

// Greatest common divisor.
export function gcd<T extends Integer>(left: T, right: T): T {
    let (a, b) = (left.abs(), right.abs());
    while (b != 0) {
        const rest = a % b;
        a = b;
        b = rest;
    }
    return a;
}

// Least common multiple.
export function lcm<T extends Integer>(left: T, right: T): T {
    if (left == 0 || right == 0) { return 0; }
    return (left / gcd(left, right) * right).abs();
}

// Largest integer whose square is at most a value.
export function integerSqrt(value: u64): u64 {
    let low: u64 = 0;
    let high: u64 = 0x100000000;
    while (high - low > 1) {
        const middle = low + (high - low) / 2;
        if (middle * middle <= value) { low = middle; } else { high = middle; }
    }
    return low;
}
