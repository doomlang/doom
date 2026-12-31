// Default values of parameters.
function second(a: i32 = "x"): i32 { return a; } //! expected i32, found str
function third(a: i32, b: i32 = a): i32 { return a + b; } //! unknown name 'a'
function fourth(a: i32, b: i32 = 2, c: i32 = 3): i32 { return a + b + c; }
function defaults(): void {
    fourth(); //! 'fourth' expects 1 to 3 arguments, found 0
    fourth(1, 2, 3, 4); //! 'fourth' expects 1 to 3 arguments, found 4
    const f = fourth;
    f(1); //! this function expects 3 arguments, found 1
    second();
    third(1, 2);
}
