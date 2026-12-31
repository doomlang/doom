// Mistakes in the types of a call are reported there, not inside of the library.
struct Token { drop_: i32; function drop(self: &mut Token): void {} }

function main(): void {
    const items = Vector.from([Token { drop_: 1 }]); //! 'from' does not work with T = Token: Token does not implement Clone, 'of' moves the values instead
    println(items.length);
}
