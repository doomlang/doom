# 0067 Uses decide the type of a number

## Context

`let i = 0; while (i < text.length)` was an error, because `i` was an `i32` and lengths are
`usize`. `let i: usize = 0;` or `0 as usize` was needed in nearly every loop.

## Decision

- A variable that starts with a plain number stays an `i32` or `f64` when the function is
  correct that way.
- If the function has mistakes, it is lowered a second time. Now the uses of these variables
  decide, as they do for `let list = Vector.new();`. The result counts if it has fewer
  mistakes, otherwise the first messages stay.

Rust decides in one pass, with types that stay unknown until the end of the function. Here,
the type of an expression is known at once, which keeps the compiler simple and quick.

## Consequences

- Correct functions are lowered once, so checking does not take longer.
- Programs that compiled before keep their types.
- A function that calls both `f(value: i32)` and `g(value: u8)` with such a variable is still
  an error, and a cast has to say what is meant.
