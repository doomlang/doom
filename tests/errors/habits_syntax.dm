// The syntax of other languages comes with advice.
struct Point { x: i32, y: i32 } //! expected ';' after a field
struct Counter {
    count: i32;
    function read(&self): i32 { return self.count; } //! parameter 'self' needs a type, such as 'self: &Type'
}
struct Other {
    count: i32;
    function add(&mut self): void {} //! parameter 'self' needs a type, such as 'self: &mut Type'
}
struct Third {
    count: i32;
    function read(self): i32 { return 1; } //! parameter 'self' needs a type, such as 'self: &Type'
}
function result() -> i32 { return 1; } //! the type of the result stands after ':', such as 'f(): i32'
function guard(n: i32): i32 {
    return match (n) {
        1 if n > 0 => 1, //! expected '(', conditions and the value of a 'match' stand in parentheses
        _ => 0,
    };
}
function condition(n: i32): void {
    if n > 0 { println("a"); } //! expected '(', conditions
}
function word(function: i32): void {} //! 'function' is a word of the language, choose another name
function bounds<T: Clone>(value: &T): T { return value.clone(); } //! the interfaces a type needs stand after 'extends'
function last(): void {}
