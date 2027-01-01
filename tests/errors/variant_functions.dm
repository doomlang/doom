// Variants in the place of functions.
enum Shape { Circle(radius: f64), Box(width: f64, height: f64), Empty }

function main(): void {
    const sizes: [i32; 2] = [1, 2];
    const a = sizes.iterate().map(Shape.Circle).collect(); //! expected f64, found &i32
    const b = sizes.iterate().map(Shape.Box).collect(); //! 'Box' expects 2 values, found 0
    const c = sizes.iterate().map(Circle).collect(); //! unknown name 'Circle', write 'Shape.Circle'
}
