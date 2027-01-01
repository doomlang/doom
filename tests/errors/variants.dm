// Variants need the name of their enum where nothing says what is expected.
enum Token { Number(value: f64), End }
enum Color { Red, Green(value: i32) }
struct Point { x: i32; }

function print(color: Color): void {}

function main(): void {
    const _a = End; //! unknown name 'End', write 'Token.End'
    const _b = Number(1); //! unknown name 'Number', write 'Token.Number'
    print(End); //! unknown name 'End', write 'Token.End'
    print(Green); //! 'Green' expects 1 value, found 0
    const _c: Color = Point; //! 'Point' is a type, not a value
}
