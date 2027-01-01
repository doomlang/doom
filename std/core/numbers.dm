import { Clone, Display, Equal, Float, Hashable, Integer, Ordered } from "./interfaces.dm";
import { countOnes, leadingZeros, maxValue, minValue, multiplyHigh, trailingZeros, sizeOf, strFrom, truncate, wrappingAdd, wrappingMul, wrappingSub, bitCast, addOverflow, subOverflow, mulOverflow } from "./intrinsics.dm";
import { String } from "../string.dm";

extern "C" {
    // A random number that the runtime picks when a program starts.
    const doom_rt_secret: u64;
}

// The seed for hashes of new maps. Compile-time code always gets the same.
export function hashSeed(): u64 {
    return unsafe { doom_rt_secret };
}

// Finalizer from SplitMix64. Always gives the same result for a number.
export function mixHash(value: u64): u64 {
    let x = wrappingAdd(value, 0x9E3779B97F4A7C15);
    x = wrappingMul(x ^ (x >> 30), 0xBF58476D1CE4E5B9);
    x = wrappingMul(x ^ (x >> 27), 0x94D049BB133111EB);
    return x ^ (x >> 31);
}

// Both halves of a product of 128 bits.
export function foldedProduct(left: u64, right: u64): u64 {
    return wrappingMul(left, right) ^ multiplyHigh(left, right);
}

// Hash two words. Without the seed, nobody can tell which ones collide.
export function hashWords(first: u64, second: u64, seed: u64): u64 {
    return foldedProduct(first ^ seed, second ^ seed.rotateLeft(32) ^ 0x9E3779B97F4A7C15);
}

// All pairs of digits.
const PAIRS = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";

// Append decimal digits, two at a time.
function formatDecimal(value: u64, out: &mut String): void {
    let digits: [u8; 20] = [0; 20];
    let at = digits.length;
    let rest = value;
    while (rest >= 100) {
        const pair = (rest % 100) as usize * 2;
        rest /= 100;
        at -= 2;
        digits[at] = PAIRS[pair];
        digits[at + 1] = PAIRS[pair + 1];
    }
    if (rest >= 10) {
        at -= 2;
        digits[at] = PAIRS[rest as usize * 2];
        digits[at + 1] = PAIRS[rest as usize * 2 + 1];
    } else {
        at -= 1;
        digits[at] = '0' + rest as u8;
    }
    out.push(unsafe { strFrom(&digits[at], digits.length - at) });
}

// Append digits in a base from 2 to 36.
export function formatUnsigned(value: u64, base: u64, out: &mut String): void {
    if (base == 10) { return formatDecimal(value, out); }
    let digits: [u8; 64] = [0; 64];
    let count: usize = 0;
    let rest = value;
    while (true) {
        const digit = (rest % base) as u8;
        digits[count] = digit < 10 ? '0' + digit : 'a' - 10 + digit;
        count += 1;
        rest = rest / base;
        if (rest == 0) { break; }
    }
    while (count > 0) {
        count -= 1;
        out.pushAscii(digits[count]);
    }
}

// Append 128 bits as decimal digits.
function formatWide(value: u128, out: &mut String): void {
    // The largest power of ten that fits into 64 bits.
    const chunk: u128 = 10000000000000000000;
    if (value < chunk) {
        formatUnsigned(value as u64, 10, out);
        return;
    }
    formatWide(value / chunk, out);
    const low = `${(value % chunk) as u64}`;
    for (const _ of low.length..19) { out.pushAscii('0'); }
    out.push(&low);
}

// Append 128 bits as digits in a base from 2 to 36.
function formatWideBase(value: u128, base: u128, out: &mut String): void {
    const rest = value / base;
    if (rest > 0) { formatWideBase(rest, base, out); }
    formatUnsigned((value % base) as u64, base as u64, out);
}

// These come before the methods of all integers and replace them.
extend u128 implements Display {
    function format(self: &u128, out: &mut String): void {
        formatWide(*self, out);
    }
}

extend i128 implements Display {
    function format(self: &i128, out: &mut String): void {
        if (*self < 0) { out.pushAscii('-'); }
        const bits = truncate<u128, i128>(*self);
        formatWide(*self < 0 ? wrappingSub(0, bits) : bits, out);
    }
}

extend<T extends Integer> T implements Clone, Display, Ordered, Hashable, Equal {
    function clone(self: &T): T {
        return *self;
    }

    function format(self: &T, out: &mut String): void {
        const value = *self;
        if (value < 0) {
            out.pushAscii('-');
            formatUnsigned(wrappingSub(0, truncate<u64, T>(value)), 10, out);
        } else {
            formatUnsigned(truncate<u64, T>(value), 10, out);
        }
    }

    function compare(self: &T, other: &T): i32 {
        return *self < *other ? -1 : *self > *other ? 1 : 0;
    }

    function equals(self: &T, other: &T): bool {
        return *self == *other;
    }

    function hash(self: &T, seed: u64): u64 {
        const high = sizeOf<T>() <= 8 ? 0 : truncate<u64, T>(*self >> (sizeOf<T>() * 4) as T);
        return hashWords(truncate<u64, T>(*self), high, seed);
    }

    function min(self: T, other: T): T {
        return self < other ? self : other;
    }

    function max(self: T, other: T): T {
        return self > other ? self : other;
    }

    function clamp(self: T, low: T, high: T): T {
        return self < low ? low : self > high ? high : self;
    }

    // The distance from zero. Traps for the smallest signed value.
    function abs(self: T): T {
        return self < 0 ? 0 - self : self;
    }

    // Integer power by repeated squaring. Traps on overflow.
    function pow(self: T, exponent: u32): T {
        let result: T = 1;
        let base = self;
        let rest = exponent;
        while (rest > 0) {
            if ((rest & 1) == 1) { result *= base; }
            rest >>= 1;
            if (rest > 0) { base *= base; }
        }
        return result;
    }

    // Integer power that returns null instead of trapping on overflow.
    function checkedPow(self: T, exponent: u32): T | null {
        let result: T = 1;
        let base = self;
        let rest = exponent;
        while (true) {
            if ((rest & 1) == 1) { result = result.checkedMul(base)?; }
            rest >>= 1;
            if (rest == 0) { return Some(result); }
            base = base.checkedMul(base)?;
        }
    }

    function isPowerOfTwo(self: T): bool {
        return self > 0 && (self & (self - 1)) == 0;
    }

    // The smallest power of two that is not below the number, or null when it
    // does not fit into the type.
    function nextPowerOfTwo(self: T): T | null {
        let power: T = 1;
        while (power < self) { power = power.checkedMul(2)?; }
        return Some(power);
    }

    // Move bits past one end back in at the other.
    function rotateLeft(self: T, count: u32): T {
        const bits = sizeOf<T>() as u32 * 8;
        const shift = count % bits;
        if (shift == 0) { return self; }
        if (bits > 64) {
            const whole = truncate<u128, T>(self);
            return truncate<T, u128>((whole << shift) | (whole >> (bits - shift)));
        }
        const value = truncate<u64, T>(self) & (maxValue<u64>() >> (64 - bits));
        return truncate<T, u64>((value << shift) | (value >> (bits - shift)));
    }

    function rotateRight(self: T, count: u32): T {
        const bits = sizeOf<T>() as u32 * 8;
        return self.rotateLeft(bits - count % bits);
    }

    // Number of bits that are one.
    function countOnes(self: T): u32 {
        return countOnes(self);
    }

    // Number of zeros before the highest bit that is one.
    function leadingZeros(self: T): u32 {
        return leadingZeros(self);
    }

    // Number of zeros after the lowest bit that is one.
    function trailingZeros(self: T): u32 {
        return trailingZeros(self);
    }

    // Append the notation of a template: 1 and 2 for `${value:x}` and
    // `${value:X}`, 3 for `b`, 4 for `o`, and 5 for the character of `c`.
    // Negative numbers show their bits.
    function formatAs(self: T, out: &mut String, notation: u32): void {
        if (notation == 5) {
            const code = self < 0 ? 0xFFFD : truncate<u64, T>(self);
            out.pushChar(code > 0x10FFFF || code >= 0xD800 && code < 0xE000 ? 0xFFFD : code as u32);
            return;
        }
        const base: u64 = match (notation) { 3 => 2, 4 => 8, _ => 16 };
        let digits = String.new();
        if (sizeOf<T>() > 8) {
            formatWideBase(truncate<u128, T>(self), base as u128, &mut digits);
        } else {
            const unused = (64 - sizeOf<T>() * 8) as u64;
            formatUnsigned(truncate<u64, T>(self) << unused >> unused, base, notation == 2 ? &mut digits : out);
        }
        out.push(notation == 2 ? digits.toUpperAscii() : digits);
    }

    // Text in a base from 2 to 36.
    @caller
    function toBase(self: T, base: u32): String {
        assert(base >= 2 && base <= 36, "base must be from 2 to 36");
        let out = String.new();
        if (sizeOf<T>() > 8) {
            const bits = truncate<u128, T>(self);
            if (self < 0) { out.pushAscii('-'); }
            formatWideBase(self < 0 ? wrappingSub(0, bits) : bits, base as u128, &mut out);
        } else if (self < 0) {
            out.pushAscii('-');
            formatUnsigned(wrappingSub(0, truncate<u64, T>(self)), base as u64, &mut out);
        } else {
            formatUnsigned(truncate<u64, T>(self), base as u64, &mut out);
        }
        return out;
    }

    // Arithmetic that returns null instead of trapping on overflow.
    function checkedAdd(self: T, other: T): T | null {
        let out: T = 0;
        return addOverflow(self, other, &mut out) ? null : Some(out);
    }

    function checkedSub(self: T, other: T): T | null {
        let out: T = 0;
        return subOverflow(self, other, &mut out) ? null : Some(out);
    }

    function checkedMul(self: T, other: T): T | null {
        let out: T = 0;
        return mulOverflow(self, other, &mut out) ? null : Some(out);
    }

    // Arithmetic that drops the bits that do not fit.
    function wrappingAdd(self: T, other: T): T {
        return wrappingAdd(self, other);
    }

    function wrappingSub(self: T, other: T): T {
        return wrappingSub(self, other);
    }

    function wrappingMul(self: T, other: T): T {
        return wrappingMul(self, other);
    }

    // Arithmetic that stops at the nearest limit of the type.
    function saturatingAdd(self: T, other: T): T {
        return self.checkedAdd(other) ?? (other < 0 ? minValue<T>() : maxValue<T>());
    }

    function saturatingSub(self: T, other: T): T {
        return self.checkedSub(other) ?? (other < 0 ? maxValue<T>() : minValue<T>());
    }

    function saturatingMul(self: T, other: T): T {
        return self.checkedMul(other) ?? ((self < 0) != (other < 0) ? minValue<T>() : maxValue<T>());
    }
}

extern "C" {
    function sqrt(value: f64): f64;
    function pow(value: f64, exponent: f64): f64;
    function floor(value: f64): f64;
    function ceil(value: f64): f64;
    function round(value: f64): f64;
    function trunc(value: f64): f64;
    function fabs(value: f64): f64;
    function sin(value: f64): f64;
    function cos(value: f64): f64;
    function tan(value: f64): f64;
    function asin(value: f64): f64;
    function acos(value: f64): f64;
    function atan(value: f64): f64;
    function atan2(y: f64, x: f64): f64;
    function exp(value: f64): f64;
    function log(value: f64): f64;
    function log2(value: f64): f64;
    function log10(value: f64): f64;
    function hypot(x: f64, y: f64): f64;
    function cbrt(value: f64): f64;
    function doom_rt_format_f64(value: f64, to: *mut u8, single: bool): i32;
    function doom_rt_format_fixed(value: f64, places: i32, to: *mut u8, limit: usize): i32;
}

function formatFloat(value: f64, single: bool, out: &mut String): void {
    let bytes: [u8; 40] = [0; 40];
    const count = unsafe { doom_rt_format_f64(value, &mut bytes[0], single) };
    out.push(unsafe { strFrom(&bytes[0], count as usize) });
}

export function appendFixed(value: f64, places: u32, out: &mut String): void {
    let bytes: [u8; 400] = [0; 400];
    const count = unsafe { doom_rt_format_fixed(value, places as i32, &mut bytes[0], 400) };
    assert(count >= 0, "too many decimal places");
    out.push(unsafe { strFrom(&bytes[0], count as usize) });
}

extend f64 implements Clone, Display, Ordered, Equal {
    function clone(self: &f64): f64 {
        return *self;
    }

    function format(self: &f64, out: &mut String): void {
        formatFloat(*self, false, out);
    }
    // Text with a fixed number of decimal places.
    function toFixed(self: f64, places: u32): String {
        let out = String.new();
        appendFixed(self, places, &mut out);
        return out;
    }
    function compare(self: &f64, other: &f64): i32 {
        return *self < *other ? -1 : *self > *other ? 1 : 0;
    }
    function equals(self: &f64, other: &f64): bool {
        return *self == *other;
    }
    function isNaN(self: f64): bool {
        return self != self;
    }
    function toBits(self: f64): u64 {
        return unsafe { bitCast<f64, u64>(self) };
    }
}

extend f32 implements Clone, Display, Ordered, Equal {
    function clone(self: &f32): f32 {
        return *self;
    }

    function format(self: &f32, out: &mut String): void {
        formatFloat(*self as f64, true, out);
    }
    function toFixed(self: f32, places: u32): String {
        return (self as f64).toFixed(places);
    }
    function compare(self: &f32, other: &f32): i32 {
        return *self < *other ? -1 : *self > *other ? 1 : 0;
    }
    function equals(self: &f32, other: &f32): bool {
        return *self == *other;
    }
    function isNaN(self: f32): bool {
        return self != self;
    }
    function toBits(self: f32): u32 {
        return unsafe { bitCast<f32, u32>(self) };
    }
}

// Mathematical functions. They compute with 64 bits.
extend<T extends Float> T {
    function sqrt(self: T): T {
        return unsafe { sqrt(self as f64) } as T;
    }

    function floor(self: T): T {
        return unsafe { floor(self as f64) } as T;
    }

    function ceil(self: T): T {
        return unsafe { ceil(self as f64) } as T;
    }

    // Halfway cases round away from zero.
    function round(self: T): T {
        return unsafe { round(self as f64) } as T;
    }

    function trunc(self: T): T {
        return unsafe { trunc(self as f64) } as T;
    }

    // Angles are in radians.
    function sin(self: T): T {
        return unsafe { sin(self as f64) } as T;
    }

    function cos(self: T): T {
        return unsafe { cos(self as f64) } as T;
    }

    function tan(self: T): T {
        return unsafe { tan(self as f64) } as T;
    }

    function asin(self: T): T {
        return unsafe { asin(self as f64) } as T;
    }

    function acos(self: T): T {
        return unsafe { acos(self as f64) } as T;
    }

    function atan(self: T): T {
        return unsafe { atan(self as f64) } as T;
    }

    function exp(self: T): T {
        return unsafe { exp(self as f64) } as T;
    }

    // Natural logarithm.
    function log(self: T): T {
        return unsafe { log(self as f64) } as T;
    }

    function log2(self: T): T {
        return unsafe { log2(self as f64) } as T;
    }

    function log10(self: T): T {
        return unsafe { log10(self as f64) } as T;
    }

    function cbrt(self: T): T {
        return unsafe { cbrt(self as f64) } as T;
    }

    function abs(self: T): T {
        return unsafe { fabs(self as f64) } as T;
    }

    function pow(self: T, exponent: T): T {
        return unsafe { pow(self as f64, exponent as f64) } as T;
    }

    // The angle of the point (x, self).
    function atan2(self: T, x: T): T {
        return unsafe { atan2(self as f64, x as f64) } as T;
    }

    function hypot(self: T, other: T): T {
        return unsafe { hypot(self as f64, other as f64) } as T;
    }

    function isFinite(self: T): bool {
        return self - self == 0.0;
    }

    function min(self: T, other: T): T {
        return self < other || other != other ? self : other;
    }

    function max(self: T, other: T): T {
        return self > other || other != other ? self : other;
    }

    function clamp(self: T, low: T, high: T): T {
        return self.max(low).min(high);
    }
}

extend bool implements Clone, Display, Ordered, Hashable, Equal {
    function clone(self: &bool): bool {
        return *self;
    }

    function format(self: &bool, out: &mut String): void {
        out.push(*self ? "true" : "false");
    }
    function compare(self: &bool, other: &bool): i32 {
        return (*self ? 1 : 0) - (*other ? 1 : 0);
    }
    function equals(self: &bool, other: &bool): bool {
        return *self == *other;
    }
    function hash(self: &bool, seed: u64): u64 {
        return hashWords(*self ? 1 : 0, 0, seed);
    }
}
