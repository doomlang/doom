enum Shape { Circle(radius: f64), Square(side: f64), Cube(side: i32), Text(name: String), Label(name: String) }

function area(shape: &Shape): f64 {
    return match (shape) {
        Circle(x) | Square(side) => 1.0, //! every alternative needs the name 'x'
        Square(x) | Cube(x) => 2.0, //! 'x' is &i32 here, and &f64 in the alternative before
        _ => 0.0,
    };
}

function nameOf(shape: Shape): String {
    return match (shape) {
        Text(name) | Label(name) if (name.length > 3) => name, //! 'name' takes its value out of one of the alternatives, which has to wait for the condition, match a reference
        _ => ``,
    };
}

function main(): void { println(`${area(&Shape.Circle(1.0))} ${nameOf(Shape.Cube(1))}`); }
