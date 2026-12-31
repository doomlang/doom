// A block where a struct was meant.
struct Point { x: i32; }

function main(): void {
    const point: Point = if (true) { x: 1 } else { x: 2 }; //! '{' starts a block here, write '({ ... })' for a struct
}
