import { Display, Equal, Float, Hashable, Integer, Ordered } from "./interfaces.dm";
import { maxValue, minValue, strFrom, truncate, wrappingAdd, wrappingMul, wrappingSub, bitCast, addOverflow, subOverflow, mulOverflow } from "./intrinsics.dm";
import { String } from "../string.dm";

// Finalizer from SplitMix64.
export function mixHash(value: u64): u64 {
    let x = wrappingAdd(value, 0x9E3779B97F4A7C15);
    x = wrappingMul(x ^ (x >> 30), 0xBF58476D1CE4E5B9);
    x = wrappingMul(x ^ (x >> 27), 0x94D049BB133111EB);
    return x ^ (x >> 31);
}

// Append digits in a base from 2 to 36.
export function formatUnsigned(value: u64, base: u64, out: &mut String): void {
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

extend<T extends Integer> T implements Display, Ordered, Hashable, Equal {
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

    function hash(self: &T): u64 {
        return mixHash(truncate<u64, T>(*self));
    }

    function min(self: T, other: T): T {
        return self < other ? self : other;
    }

    function max(self: T, other: T): T {
        return self > other ? self : other;
    }

    // Text in a base from 2 to 36.
    function toBase(self: T, base: u32): String {
        assert(base >= 2 && base <= 36, "base must be from 2 to 36");
        let out = String.new();
        if (self < 0) {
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

    // Arithmetic that stops at the nearest limit of the type.
    function saturatingAdd(self: T, other: T): T {
        return self.checkedAdd(other) ?? (other < 0 ? minValue<T>() : maxValue<T>());
    }

    function saturatingSub(self: T, other: T): T {
        return self.checkedSub(other) ?? (other < 0 ? maxValue<T>() : minValue<T>());
    }
}

extern "C" {
    function doom_rt_format_f64(value: f64, to: *mut u8, single: bool): i32;
    function doom_rt_format_fixed(value: f64, places: i32, to: *mut u8, limit: usize): i32;
}

function formatFloat(value: f64, single: bool, out: &mut String): void {
    let bytes: [u8; 40] = [0; 40];
    const count = unsafe { doom_rt_format_f64(value, &mut bytes[0], single) };
    out.push(unsafe { strFrom(&bytes[0], count as usize) });
}

function appendFixed(value: f64, places: u32, out: &mut String): void {
    let bytes: [u8; 400] = [0; 400];
    const count = unsafe { doom_rt_format_fixed(value, places as i32, &mut bytes[0], 400) };
    assert(count >= 0, "too many decimal places");
    out.push(unsafe { strFrom(&bytes[0], count as usize) });
}

extend f64 implements Display, Ordered, Equal {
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

extend f32 implements Display, Ordered, Equal {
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

extend bool implements Display, Ordered, Hashable, Equal {
    function format(self: &bool, out: &mut String): void {
        out.push(*self ? "true" : "false");
    }
    function compare(self: &bool, other: &bool): i32 {
        return (*self ? 1 : 0) - (*other ? 1 : 0);
    }
    function equals(self: &bool, other: &bool): bool {
        return *self == *other;
    }
    function hash(self: &bool): u64 {
        return mixHash(*self ? 1 : 0);
    }
}
