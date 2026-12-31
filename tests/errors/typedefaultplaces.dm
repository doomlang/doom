struct Three<A = u8, B> { a: A; b: B; } //! type parameter 'B' needs a default too, because the one before it has one
interface Four<T = u8> { function f(self: &Self): T; } //! only types and functions can have defaults for type parameters
function main(): void {}
