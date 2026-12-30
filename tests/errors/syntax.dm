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
    Case(value), //! parameter 'value' needs a type
}
