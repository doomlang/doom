function first(): i32 {
    const x = ; //! expected an expression
    return 1;
}
function second(): i32 {
    let 5 = 1; //! expected an identifier
    return 1;
}
function third() i32 { //! expected ';'
    return 2;
}
function untyped(i32) {} //! parameter 'i32' needs a type
enum Untyped {
    Case(value), //! the values of a variant have names
}
struct Twice {
    x: i32;
    x: i32; //! 'x' is declared more than once
}
enum Cases {
    A,
    A, //! 'A' is declared more than once
}
function parameters(a: i32, a: i32): void {} //! 'a' is declared more than once
function types<T, T>(value: T): void {} //! 'T' is declared more than once
function names(): void {
    const (left, left) = (1, 2); //! 'left' is declared more than once
    const _add = (n: i32, n: i32): i32 => n; //! 'n' is declared more than once
}
