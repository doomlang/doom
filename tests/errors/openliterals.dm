// Struct literals whose type is missing or something else.
struct Point { x: i32; y: i32 = 0; }

function show<T>(value: T): void { drop(value); }
function drop<T>(value: T): void {}
function take(point: &Point): void { println(point.x + point.y); }

function main(): void {
    const free = { x: 1 }; //! the type of this struct is not known here, write it before the '{'
    show({ x: 1 }); //! the type of this struct is not known here
    const number: i32 = { x: 1 }; //! expected i32, found the fields of a struct
    const wrong: Point = { x: 1, z: 1 }; //! Point has no field 'z'
    const less: Point = {}; //! missing fields: x
    const made: Vector<Point> = [{ x: 1 }]; //! expected Vector<Point>, found [Point; 1], write 'Vector.of([...])'
    const none: Vector<Point> = []; //! write 'Vector.new()'
    take({ x: 1 }); //! expected &Point, found Point, borrow it with '&'
}
