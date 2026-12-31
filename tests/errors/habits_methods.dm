// Methods that are called something else.
function main(): void {
    let items = [3, 1, 2];
    items.sort((a, b) => a - b); //! 'sort' expects 0 arguments, found 1, 'sortBy' takes a comparison
    const byte: u8 = 'a';
    println(byte.isDigit()); //! u8 has no method 'isDigit', call 'isDigit(...)' of std/ascii
    println(items[0] ** 2); //! cannot dereference i32, call 'pow' for a power
    let later = Vector.new(); //! the type arguments of 'Vector' cannot be inferred here, write them as in 'Vector<...>'
    later.push(1);
}
