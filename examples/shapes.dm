// Structs, enums, interfaces, and values of different types in one list.
import { Owned } from "std/box";

const PI = 3.141592653589793;

interface Shape {
    function area(self: &Self): f64;

    function describe(self: &Self): String {
        return `a shape of ${self.area().toFixed(2)} square units`;
    }
}

struct Circle implements Shape {
    radius: f64;

    function area(self: &Circle): f64 {
        return PI * self.radius * self.radius;
    }
}

enum Polygon implements Shape {
    Rectangle(width: f64, height: f64),
    Triangle(base: f64, height: f64),

    function area(self: &Polygon): f64 {
        return match (self) {
            Rectangle(width, height) => *width * *height,
            Triangle(base, height) => *base * *height / 2.0,
        };
    }

    function describe(self: &Polygon): String {
        const name = match (self) {
            Rectangle(_, _) => "rectangle",
            Triangle(_, _) => "triangle",
        };
        return `a ${name} of ${self.area().toFixed(2)} square units`;
    }
}

function main(): void {
    let shapes = Vector<Owned<dyn Shape>>.new();
    shapes.push(Owned.from(Circle { radius: 1.5 }));
    shapes.push(Owned.from(Polygon.Rectangle(2.0, 3.5)));
    shapes.push(Owned.from(Polygon.Triangle(4.0, 1.0)));
    for (const shape of &shapes) { println(shape.get().describe()); }
    println(`total: ${shapes.iterate().map((shape) => shape.get().area()).reduce(0.0, (sum, area) => sum + area)}`);
}
