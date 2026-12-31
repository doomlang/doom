// Conditions with patterns follow the rules of `match`.
enum Shape { Circle(radius: i32), Named(name: String), Empty }

function check(x: i32, y: i32, shape: &Shape): void {
    if (x is z) { println("a"); } //! 'z' matches every value, compare with '=='
    if (x is _) { println("a"); } //! '_' matches every value
    if (shape is Named(name) || y == 1) { println(name); } //! unknown name 'name'
    if (!(shape is Named(name))) { println(name); } //! unknown name 'name'
    if (x is Some(1)) { return; } //! i32 has no variant 'Some'
    if ((1, 2) is (a, a)) { return; } //! 'a' is declared more than once
    if (unknown is Some(text)) { println(text); } //! unknown name 'unknown'
}
