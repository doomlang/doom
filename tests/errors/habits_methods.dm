// Methods that are called something else.
import { Box, Rc } from "std/box";

function main(): void {
    let items = [3, 1, 2];
    items.sort((a, b) => a - b); //! 'sort' expects 0 arguments, found 1, 'sortBy' takes a comparison
    const byte: u8 = 'a';
    println(byte.isDigit()); //! u8 has no method 'isDigit', call 'isDigit(...)' of std/ascii
    println(items[0] ** 2); //! cannot dereference i32, call 'pow' for a power
    let later = Vector.new(); //! the type arguments of 'Vector' cannot be inferred here, write them as in 'Vector<...>'
    println(later.length);
}

interface Shape { function area(self: &Self): f64; }
struct Square implements Shape { side: f64; function area(self: &Square): f64 { return self.side * self.side; } }
function first(shapes: &Vector<Box<dyn Shape>>): f64 { return 0.0; } //! 'Box' needs one type of a known size, 'Owned<dyn Shape>' of std/box holds any that implements the interface
function boxed(square: &Box<Square>): f64 { return square.area(); } //! Box<Square> has no method 'area', call 'get()' first
function field(square: &Rc<Square>): f64 { return square.side; } //! Rc<Square> has no field 'side', call 'get()' first
function grow(): void {
    let line = String.new();
    line += "a"; //! operator '+' does not accept String, add to text with 'push(...)'
    println(line);
}
