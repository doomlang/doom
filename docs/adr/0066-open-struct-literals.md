# 0066 Struct literals without a type

## Context

A function with many settings takes a struct with defaults. Each call had to name that
struct and import it: `connect(ConnectOptions { port: 80 })`. The name says nothing new
when the parameter already has the type.

## Decision

- `{ x: 1, y: 2 }` and `{}` are literals of the struct that is expected at that place.
  Without an expected struct, or with another type, they are an error.
- A `{` at the start of a statement or after a condition stays a block. One that starts like
  a literal gets an error that suggests parentheses.
- After `=>` and `??`, both are possible. `{ x: 1 }`, `{ x, y }`, and `{ ...point }` cannot be
  blocks, because a name before `:` is only a label if a loop follows. TypeScript needs
  parentheses for all of them. `{ x }` stays a block, as it was.
- They never create a type of their own. DOOM has no anonymous structs, tuples do that job.

## Consequences

- `options: Options = {}` gives a function named options that calls can leave out.
- A generic parameter such as `value: T` expects nothing, so its literal still needs a name.
