interface Shape {
    function area(self: &Self): i32;
    function twice(self: Self): i32 { return self.area() * 2; }
}

function double(shape: &dyn Shape): i32 {
    return shape.twice(); //! method 'twice' cannot be called through 'dyn'
}

struct Square implements Shape { function area(_self: &Square): i32 { return 1; } }

struct Zero implements Iterator<i32> {
    function next(_self: &mut Zero): i32 | null {
        return null;
    }
}

function show(items: &mut dyn Iterator<i32>): void {
    const _ = items.count();
}

function first<I extends Iterator<T>, T>(items: I): T | null {
    let own = items;
    return own.next();
}

function main(): void {
    println(`${double(&Square {})}`);
    show(&mut Zero {});
    const _a = first(Zero {});
    const _b = first(5); //! type argument 'T' of 'first' cannot be inferred
}
