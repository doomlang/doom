struct Point { x: i32; y: i32; }
struct Held {
    text: String;

    function drop(self: &mut Held): void {}
}
function main(): void {
    const { x, z } = Point { x: 1, y: 2 }; //! Point has no field 'z'
    const { q } = 5; //! this pattern does not match i32
    const p = Point { x: x, y: 2 };
    match (p) { { x: 1 } => {} } //! this match does not cover every value, add a '_' arm
    const { text } = Held { text: String.from("a") }; //! cannot move a field out of Held because it has a 'drop' method
    const { data } = &Vector<i32>.new(); //! field 'data' is private
}
