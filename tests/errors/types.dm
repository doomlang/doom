interface Shape { function area(self: &Self): f64; }
struct Square implements Shape { side: f64; } //! missing method 'area' of Shape
enum Color { Red, Green, Blue }
struct Hidden { private value: i32; readonly count: i32; }

function mismatch(): i32 { return "text"; } //! expected i32, found str
function noReturn(): i32 {} //! 'noReturn' can end without returning i32
function unknown(): void { println(nothing); } //! unknown name 'nothing'
function arguments(a: i32): void { arguments(1, 2); } //! 'arguments' expects 1 argument, found 2
function literal(): u8 { return 300; } //! 300 does not fit into u8
function constant(): void {
    const x = 1;
    x = 2; //! cannot change 'x' because it is not declared with 'let'
}
function missingCase(color: Color): i32 {
    return match (color) { //! this match does not cover 'Blue'
        Red => 1,
        Green => 2,
    };
}
function optional(x: i32 | null): i32 {
    return x + 1; //! operator '+' does not accept i32 | null
}
function fails(): Result<i32, String> { return Ok(1); }
function ignored(): void {
    fails(); //! this Result is not used, handle it or write 'const _ = ...'
}
function wrongPropagate(): i32 {
    return fails()?; //! operator '?' requires a function that returns a Result
}
function pointer(p: *const i32): i32 {
    return *p; //! dereferencing a pointer requires an 'unsafe' block
}
function condition(): void {
    if (1) {} //! expected bool, found i32
}
function mixed(a: i32, b: i64): i64 {
    return a + b; //! operator '+' needs operands of one type, found i32 and i64
}
function noMethod(): void {
    "text".explode(); //! str has no method 'explode'
}
function noField(square: &Square): void {
    println(square.width); //! Square has no field 'width'
}
function similar(square: &Square, items: &mut Vector<i32>): void {
    items.pussh(1); //! Vector<i32> has no method 'pussh', did you mean 'push'?
    println(items.size()); //! Vector<i32> has no method 'size', did you mean 'length'?
    println(items.includes(&1)); //! did you mean 'contains'?
    println(square.sdie); //! Square has no field 'sdie', did you mean 'side'?
    println(items.isEmpty); //! call the method with '()'
    println(items.iterate().any((x) => *x == 1)); //! did you mean 'some'?
    println(sqare.side); //! unknown name 'sqare', did you mean 'square'?
}
function sorted(items: &Map<String, i32>): void {
    const heap = Heap<i32>.new(); //! unknown type 'Heap', import it from "std/heap"
}
function largest<T extends Ordered>(a: T, b: T): T { return a > b ? a : b; }
function bound(square: Square, other: Square): Square {
    return largest(square, other); //! Square does not implement Ordered
}
function outside(): void {
    break; //! 'break' is only allowed inside a loop
}
function displays(square: &Square): void {
    println(square); //! Square does not implement Display
}
function structFields(): Square {
    return Square {}; //! missing fields: side
}

function start(run: (move () => void) & ThreadSafe): void {}
function share(run: (() => void) & ThreadSafe): void {}
function threads(p: *mut i32): void {
    let n = 1;
    start(() => println(n)); //! write 'move' before its parameters
    start(move () => { p as usize; }); //! *mut i32 is not ThreadSafe
    share(() => { n += 1; }); //! threads cannot change 'n' together
    const plain = () => {};
    share(plain); //! expected (() => void) & ThreadSafe, found () => void
}
function ranges(): void {
    const _half = (1..); //! a range outside of an index needs a start and an end
    const _floats = (1.0..2.0); //! a range needs two integers of one type
}
function untyped(): void {
    const fixed = 1;
    let (a, b) = (1, "x");
    (a, b) = (2, 3); //! expected str, found i32
    (a, fixed) = (1, 2); //! it is not declared with 'let'
}
struct Shown {
    function format(self: &Shown, out: &mut i32): void {} //! 'format' does not match its declaration in Display: format(self: &Self, out: &mut String): void
}
extend Shown implements Display {}
