// Words that other languages put before methods.
struct Point {
    x: i32;
    static function origin(): Point { return { x: 0 }; } //! remove 'static', a function without 'self' is called on the type
}

function main(): void {}
