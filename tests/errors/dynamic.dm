struct Zero implements Iterator<i32> {
    function next(_self: &mut Zero): i32 | null {
        return null;
    }
}

function show(items: &mut dyn Iterator<i32>): void {
    const _ = items.count(); //! method 'count' cannot be called through 'dyn'
}

function first<I extends Iterator<T>, T>(items: I): T | null {
    let own = items;
    return own.next();
}

function main(): void {
    show(&mut Zero {});
    const _a = first(Zero {});
    const _b = first(5); //! type argument 'T' of 'first' cannot be inferred
}
