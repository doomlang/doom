// `..` only stands for the other elements of a list.
enum Shape { Circle(radius: f64), Box(width: f64, height: f64) }

function isBox(shape: &Shape): bool {
    return match (shape) { Box(..) => true, _ => false }; //! write '_' for each value instead of '..'
}

function main(): void {
    println(isBox(&Shape.Circle(1.0)));
}
