// The first program of the language specification. Its exit code is 55.
function fibonacci(n: i64): i64 {
    if (n <= 1) { return n; }
    return fibonacci(n - 1) + fibonacci(n - 2);
}

function main(): i32 {
    return fibonacci(10) as i32;
}
