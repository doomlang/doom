// Two extensions that ask for each other.
interface First { function first(self: &Self): i32; }
interface Second { function second(self: &Self): i32; }

extend<T extends First> T implements Second { function second(self: &T): i32 { return 1; } }
extend<T extends Second> T implements First { function first(self: &T): i32 { return 2; } }

function use<T extends First>(value: &T): void {}

function main(): void { use(&5); } //! i32 does not implement First
