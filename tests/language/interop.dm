// C layouts, unions, variable arguments, and 128-bit integers.
import { countOnes, leadingZeros, trailingZeros } from "std/core/intrinsics";

extern "C" union Bits {
    whole: u32;
    part: f32;
    bytes: [u8; 4];
}

@repr("C")
struct Pixel {
    red: u8;
    depth: f32;
}

extern "C" {
    function snprintf(out: *mut u8, size: usize, format: *const u8, ...): c_int;
    function abs(value: c_int): c_int;
}

export extern "C" function doom_test_scale(pixel: Pixel, factor: c_int): c_longlong {
    return pixel.red as c_longlong * factor as c_longlong;
}

test "unions share their storage" {
    let bits = Bits { part: 1.0 };
    unsafe {
        assert(bits.whole == 0x3F800000);
        bits.whole = 0x40000000;
        assert(bits.part == 2.0);
    }
    assert(sizeOf<Bits>() == 4 && sizeOf<Pixel>() == 8);
}

test "variable arguments" {
    let buffer: [u8; 64] = [0; 64];
    const half: f32 = 2.5;
    const count = unsafe { snprintf(&mut buffer[0], 64, c"%lld %.2f %s %c %d", 5 as i64, half, c"x", 'y', -7) };
    assert(String.fromUtf8(buffer[..count as usize])! == "5 2.50 x y -7");
    assert(unsafe { abs(-3) } == 3);
    assert(doom_test_scale(Pixel { red: 7, depth: 0.0 }, 6) == 42);
}

test "functions can be null for C" {
    unsafe {
        const missing = 0 as extern "C" (i32) => i32;
        assert(missing as usize == 0);
        const known: extern "C" (i32) => i32 = abs;
        const again = (known as usize) as extern "C" (i32) => i32;
        assert(again(-4) == 4);
    }
}

test "128-bit integers" {
    const big: u128 = 1 << 100;
    assert(`${big}` == "1267650600228229401496703205376");
    assert(`${big - 1}` == "1267650600228229401496703205375");
    assert(big >> 90 == 1024 && big % 1000 == 376);
    const debt: i128 = -10000000000;
    assert(`${debt * debt * debt}` == "-1000000000000000000000000000000");
    assert(`${i128Limit()}` == "170141183460469231731687303715884105727");
    assert(`${-i128Limit() - 1}` == "-170141183460469231731687303715884105728");
    assert((big as f64) as u128 == big && (debt as i64) as i128 == debt);
    assert(debt < 0 && debt.abs() == 10000000000 && big.max(5) == big);
    assert(i128Limit().checkedMul(2) == null && i128Limit().checkedAdd(1) == null);
    assert(leadingZeros(big) == 27 && trailingZeros(big) == 100 && countOnes(big - 1) == 100);
    assert(debt.checkedMul(-3) == 30000000000);
}

function i128Limit(): i128 {
    return ((1 as u128 << 127) - 1) as i128;
}
