# 0058 Operators for own types, and default values

## Context

Code for games, graphics, and mathematics was hard to read, because
`a.plus(&b.times(2.0))` stood where everyone expects `a + b * 2.0`. Functions
with many settings needed several names, such as `connect` and `connectWithin`.

## Decision

A type gets an operator by implementing an interface such as `Add`, just as
`Equal` already enables `==`. Both sides have the same type, and the result has
it too. The only exception is `Scale<N>`, which multiplies by another type.

The last parameters of a function can have default values.

## Reasons

- Both change nothing for programs that exist. A method that happens to be
  called `add` is no operator until its type implements the interface.
- One meaning for each pair of types keeps errors short and compiling fast.
  Interfaces with a free right side and result need a search for the right
  one, and make types harder to infer.
- Scaling a vector is so common that it deserves the exception. For a matrix
  times a vector, a method with a name says more.
- Default values see no names around the call and no other parameters, so that
  they mean the same everywhere.
- Overloads would make it unclear which function a call means. They are still
  not planned.
