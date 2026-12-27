struct Pair { value: i32; flag: bool; }

function identity<T>(value: T): T {
    const copy: T = value;
    return copy;
}

function repeat<T>(value: T, depth: i32): T {
    if (depth == 0) { return identity<T>(value); }
    return repeat<T>(value, depth - 1);
}

function main(): i32 {
    const pair = repeat<Pair>(Pair { value: 40, flag: true }, 2);
    if (!repeat<bool>(pair.flag, 1)) { return 1; }
    return (((identity))<i64>(pair.value as i64) + (addend)()) as i32;
}

function addend(): i64 { return 2; }
