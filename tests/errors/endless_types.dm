// A type that grows with every call has no end.
struct Box<T> { value: T; }

function nest<T>(value: T, count: i32): i32 {
    return count == 0 ? 0 : nest(Box { value: value }, count - 1); //! every call of 'nest' needs another copy of it, for a longer type each time
}

function main(): void {
    const _ = nest(5, 3);
}
