// A function that ends in a value without `return`, also inside of `match` and `if`.
function choose(x: i32): i32 {
    if (x > 1) { 1 } else { 2 } //! use 'return' to return a value from a function
}

function parse(x: i32): Result<i32, String> {
    match (x) { //! use 'return' to return a value from a function
        1 => Ok(2),
        _ => Err("no".toString()),
    }
}

function mistaken(x: i32): Result<i32, String> {
    match (x) { //! use 'return' to return a value from a function
        1 => Ok(unknown), //! unknown name 'unknown'
        2 => Ok(1),
        _ => Err("no".toString()),
    }
}

function done(x: i32): Result<void, String> {
    if (x > 1) { Ok() } else { Err("no".toString()) } //! use 'return' to return a value from a function
}

async function later(x: i32): i32 {
    match (x) { 1 => 2, _ => 3 } //! use 'return' to return a value from a function
}

function partly(x: i32): i32 { //! 'partly' can end without returning i32
    match (x) { 1 => println("a"), _ => { return 1; } }
}

function complete(x: i32): i32 {
    match (x) { 1 => { return 2; }, _ => { return 3; } }
}

function report(x: i32): Result<void, String> {
    match (x) { 1 => println("a"), _ => println("b") }
}

function main(): void {
    println(choose(1) + partly(1) + complete(1));
}
