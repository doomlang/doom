// Calls functions. Recursion with little work in each call.
function fibonacci(n: i32): i64 { return n < 2 ? n as i64 : fibonacci(n - 1) + fibonacci(n - 2); }

function main(): void { println(fibonacci(38)); }
