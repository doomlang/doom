import { i32x4, addWrap, bitAnd, bitOr, bitXor, lane } from "std/simd";

function adjust(input: i32x4, other: i32x4): i32x4 {
    return bitOr(bitAnd(addWrap(input, other), i32x4(-1, -1, 0, 0)), bitXor(i32x4(0, 0, 7, 0), i32x4(0, 0, 0, 5)));
}

function main(): i32 {
    const result = adjust(i32x4(2147483647, 29, 0, 0), i32x4(1, 1, 0, 0));
    if (lane(result, 0) != -2147483648) { return 1; }
    return lane(result, 1) + lane(result, 2) + lane(result, 3);
}
