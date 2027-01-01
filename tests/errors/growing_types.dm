struct Growing<T> { value: T; next: (&Growing<Vector<T>>) | null; } //! Growing contains larger and larger versions of itself

function main(): void { println(Growing<i32> { value: 1, next: null }.value); }
