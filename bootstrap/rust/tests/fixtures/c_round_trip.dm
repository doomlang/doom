extern "C" {
    function c_mix(a: i64, b: c_int, c: i64, d: c_int, e: i64, f: c_int, g: i64, h: c_int, i: i64): i64;
    function c_set(value: c_int): void;
    function c_read(): c_int;
}

export extern "C" function doom_delta(a: i64, b: c_int): i64 {
    return a - (b as i64);
}

export extern "C" function doom_nop(): void {
    return;
}

unsafe function main(): i32 {
    const wide: i64 = 4294967296;
    c_set(c_mix(wide, -7, 3, 5, 11, 13, 17, 19, 23) as i32);
    return c_read();
}
