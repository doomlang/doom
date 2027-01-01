// Names in conditions, fallbacks after comparisons, and lists that grow.
struct Point { x: i32; y: i32; }

function bounds<T: Ordered + Clone>(value: &T): T { return value.clone(); } //! the interfaces a type needs stand after 'extends'

function main(): void {
    let points = Vector.of([Point { x: 1, y: 2 }]);
    while (const { x, y } = points.pop()) { println(x + y); } //! a condition names a value with 'is', write 'points.pop() is Some({ x, y })'
    if (let first = points.first()) { println(first.x); } //! a condition names a value with 'is', write 'points.first() is Some(first)'
    println(`${bounds(&1)}`);
}
