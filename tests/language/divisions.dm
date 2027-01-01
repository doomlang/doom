// Divisions by constants, which the optimizer replaces by products. Every
// result is compared with a division by a number that nobody knows before.
import { args } from "std/process";

// The same number, but only when the program runs.
function hidden<T extends Clone>(value: T): T {
    const list = [value].toVector();
    return list[args().length / 1000].clone();
}

test "divide u8 by constants" {
    const numbers: [u8; 11] = [0, 1, 2, 9, 99, 100, 127, 128, 170, 254, u8.MAX];
    for (const x of numbers) {
        assert(x / 3 == x / hidden<u8>(3) && x % 3 == x % hidden<u8>(3));
        assert(x / 7 == x / hidden<u8>(7) && x % 7 == x % hidden<u8>(7));
        assert(x / 10 == x / hidden<u8>(10) && x % 10 == x % hidden<u8>(10));
        assert(x / 100 == x / hidden<u8>(100) && x % 100 == x % hidden<u8>(100));
        assert(x / u8.MAX == x / hidden<u8>(u8.MAX) && x % u8.MAX == x % hidden<u8>(u8.MAX));
    }
}

test "divide i8 by constants" {
    const numbers: [i8; 18] = [0, 1, 2, 9, 99, 100, 63, 64, 84, 126, i8.MAX, -1, -2, -9, -100, -64, -127, i8.MIN];
    for (const x of numbers) {
        assert(x / 2 == x / hidden<i8>(2) && x % 2 == x % hidden<i8>(2));
        assert(x / 3 == x / hidden<i8>(3) && x % 3 == x % hidden<i8>(3));
        assert(x / -5 == x / hidden<i8>(-5) && x % -5 == x % hidden<i8>(-5));
        assert(x / 10 == x / hidden<i8>(10) && x % 10 == x % hidden<i8>(10));
        assert(x / 64 == x / hidden<i8>(64) && x % 64 == x % hidden<i8>(64));
        assert(x / i8.MIN == x / hidden<i8>(i8.MIN) && x % i8.MIN == x % hidden<i8>(i8.MIN));
        assert(x / i8.MAX == x / hidden<i8>(i8.MAX) && x % i8.MAX == x % hidden<i8>(i8.MAX));
    }
}

test "divide u16 by constants" {
    const numbers: [u16; 11] = [0, 1, 2, 9, 99, 100, 32767, 32768, 43690, 65534, u16.MAX];
    for (const x of numbers) {
        assert(x / 7 == x / hidden<u16>(7) && x % 7 == x % hidden<u16>(7));
        assert(x / 10 == x / hidden<u16>(10) && x % 10 == x % hidden<u16>(10));
        assert(x / 641 == x / hidden<u16>(641) && x % 641 == x % hidden<u16>(641));
        assert(x / 1000 == x / hidden<u16>(1000) && x % 1000 == x % hidden<u16>(1000));
        assert(x / u16.MAX == x / hidden<u16>(u16.MAX) && x % u16.MAX == x % hidden<u16>(u16.MAX));
    }
}

test "divide i16 by constants" {
    const numbers: [i16; 18] = [0, 1, 2, 9, 99, 100, 16383, 16384, 21844, 32766, i16.MAX, -1, -2, -9, -100, -16384, -32767, i16.MIN];
    for (const x of numbers) {
        assert(x / 7 == x / hidden<i16>(7) && x % 7 == x % hidden<i16>(7));
        assert(x / -10 == x / hidden<i16>(-10) && x % -10 == x % hidden<i16>(-10));
        assert(x / 1000 == x / hidden<i16>(1000) && x % 1000 == x % hidden<i16>(1000));
        assert(x / i16.MIN == x / hidden<i16>(i16.MIN) && x % i16.MIN == x % hidden<i16>(i16.MIN));
    }
}

test "divide u32 by constants" {
    const numbers: [u32; 11] = [0, 1, 2, 9, 99, 100, 2147483647, 2147483648, 2863311530, 4294967294, u32.MAX];
    for (const x of numbers) {
        assert(x / 3 == x / hidden<u32>(3) && x % 3 == x % hidden<u32>(3));
        assert(x / 7 == x / hidden<u32>(7) && x % 7 == x % hidden<u32>(7));
        assert(x / 10 == x / hidden<u32>(10) && x % 10 == x % hidden<u32>(10));
        assert(x / 14 == x / hidden<u32>(14) && x % 14 == x % hidden<u32>(14));
        assert(x / 641 == x / hidden<u32>(641) && x % 641 == x % hidden<u32>(641));
        assert(x / 1000000007 == x / hidden<u32>(1000000007) && x % 1000000007 == x % hidden<u32>(1000000007));
        assert(x / u32.MAX == x / hidden<u32>(u32.MAX) && x % u32.MAX == x % hidden<u32>(u32.MAX));
    }
}

test "divide i32 by constants" {
    const numbers: [i32; 18] = [0, 1, 2, 9, 99, 100, 1073741823, 1073741824, 1431655764, 2147483646, i32.MAX, -1, -2, -9, -100, -1073741824, -2147483647, i32.MIN];
    for (const x of numbers) {
        assert(x / 2 == x / hidden<i32>(2) && x % 2 == x % hidden<i32>(2));
        assert(x / 3 == x / hidden<i32>(3) && x % 3 == x % hidden<i32>(3));
        assert(x / 7 == x / hidden<i32>(7) && x % 7 == x % hidden<i32>(7));
        assert(x / -7 == x / hidden<i32>(-7) && x % -7 == x % hidden<i32>(-7));
        assert(x / 10 == x / hidden<i32>(10) && x % 10 == x % hidden<i32>(10));
        assert(x / 1024 == x / hidden<i32>(1024) && x % 1024 == x % hidden<i32>(1024));
        assert(x / -4096 == x / hidden<i32>(-4096) && x % -4096 == x % hidden<i32>(-4096));
        assert(x / 1000000007 == x / hidden<i32>(1000000007) && x % 1000000007 == x % hidden<i32>(1000000007));
        assert(x / i32.MAX == x / hidden<i32>(i32.MAX) && x % i32.MAX == x % hidden<i32>(i32.MAX));
        assert(x / i32.MIN == x / hidden<i32>(i32.MIN) && x % i32.MIN == x % hidden<i32>(i32.MIN));
    }
}

test "divide u64 by constants" {
    const numbers: [u64; 11] = [0, 1, 2, 9, 99, 100, 9223372036854775807, 9223372036854775808, 12297829382473034410, 18446744073709551614, u64.MAX];
    for (const x of numbers) {
        assert(x / 3 == x / hidden<u64>(3) && x % 3 == x % hidden<u64>(3));
        assert(x / 7 == x / hidden<u64>(7) && x % 7 == x % hidden<u64>(7));
        assert(x / 10 == x / hidden<u64>(10) && x % 10 == x % hidden<u64>(10));
        assert(x / 14 == x / hidden<u64>(14) && x % 14 == x % hidden<u64>(14));
        assert(x / 28 == x / hidden<u64>(28) && x % 28 == x % hidden<u64>(28));
        assert(x / 1000000007 == x / hidden<u64>(1000000007) && x % 1000000007 == x % hidden<u64>(1000000007));
        assert(x / 6148914691236517205 == x / hidden<u64>(6148914691236517205) && x % 6148914691236517205 == x % hidden<u64>(6148914691236517205));
        assert(x / 9223372036854775809 == x / hidden<u64>(9223372036854775809) && x % 9223372036854775809 == x % hidden<u64>(9223372036854775809));
        assert(x / u64.MAX == x / hidden<u64>(u64.MAX) && x % u64.MAX == x % hidden<u64>(u64.MAX));
    }
}

test "divide i64 by constants" {
    const numbers: [i64; 18] = [0, 1, 2, 9, 99, 100, 4611686018427387903, 4611686018427387904, 6148914691236517204, 9223372036854775806, i64.MAX, -1, -2, -9, -100, -4611686018427387904, -9223372036854775807, i64.MIN];
    for (const x of numbers) {
        assert(x / 2 == x / hidden<i64>(2) && x % 2 == x % hidden<i64>(2));
        assert(x / 3 == x / hidden<i64>(3) && x % 3 == x % hidden<i64>(3));
        assert(x / 7 == x / hidden<i64>(7) && x % 7 == x % hidden<i64>(7));
        assert(x / -7 == x / hidden<i64>(-7) && x % -7 == x % hidden<i64>(-7));
        assert(x / 10 == x / hidden<i64>(10) && x % 10 == x % hidden<i64>(10));
        assert(x / 86400 == x / hidden<i64>(86400) && x % 86400 == x % hidden<i64>(86400));
        assert(x / -1073741824 == x / hidden<i64>(-1073741824) && x % -1073741824 == x % hidden<i64>(-1073741824));
        assert(x / i64.MAX == x / hidden<i64>(i64.MAX) && x % i64.MAX == x % hidden<i64>(i64.MAX));
        assert(x / i64.MIN == x / hidden<i64>(i64.MIN) && x % i64.MIN == x % hidden<i64>(i64.MIN));
    }
}

test "a quotient and its rest" {
    for (const x of [0, 7, -7, 123456789, -123456789]) {
        const (divisor, half) = (hidden(10), hidden(2));
        const (rest, whole) = (x % divisor, x / divisor);
        assert(whole * 10 + rest == x && rest == x % 10 && whole == x / 10);
        assert(x / half * 2 + x % half == x && x % 8 + x / 8 * 8 == x);
    }
}
