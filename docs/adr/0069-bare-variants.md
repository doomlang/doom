# 0069 Variants without the name of their enum

## Context

A pattern says `Number(value)`, but an expression had to say `Token.Number(value)`, even in
`let token: Token = ...`. Parsers and interpreters repeated the name of the enum on nearly
every line. Only `Some`, `None`, `Ok`, and `Err` worked alone.

## Decision

- A name that is no variable, function, or constant can be a variant of the enum that is
  expected at this place, also inside of an optional type.
- A type with the same name does not get in the way, since a type is not a value. So
  `enum Shape { Circle(circle: Circle) }` allows `Circle({ radius: 1 })`.
- Without an expected enum it is an error, and the message names the enum.
- Where a function is expected, a variant with values stands for a closure that builds it.

Swift writes `.number(value)` for this. The dot tells readers that a name is a variant, but
then patterns would need it too, or both would look different.

## Consequences

- Programs that compiled before keep their meaning, because only unknown names and types in
  the place of values change.
- A new variable or function with the name of a variant takes its place. The types then
  differ in nearly all cases, which is an error.
