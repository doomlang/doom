// A block where a struct was meant.
struct Point { x: i32; }

function main(): void {
    const points: Vector<Point> = [1, 2].iterate().map((x) => { x: *x }).collect(); //! '{' starts a block here, write '({ ... })' for a struct
}
