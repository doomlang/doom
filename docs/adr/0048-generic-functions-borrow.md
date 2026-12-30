# 0048 Borrow arguments of generic functions that take `&T`

## Context

`println(list)` took the list away, because its parameter had the type `T`.
Using the list again was an error, which surprises everyone who wants to look
at a value twice. With the parameter `&T`, `println(list)` could not find out
what `T` is.

## Decision

When a parameter is `&T` and `T` is a type parameter of the function, an
argument that is not a reference is borrowed. `print`, `println`, and
`printError` take `&T`.

Everything else stays explicit: a function that takes `&Point` needs `&point`,
and `&mut` is always written.

## Reasons

- Before, such a call was always an error, so no program changes its meaning.
- Template literals and methods already borrow what they use.
- Borrowing every argument would hide at the call whether a function keeps a
  value.
