# 0059 Struct patterns, items of maps, and more defaults

## Context

Tuples could be taken apart, structs could not. Changing an entry of a map took
`*map.getOrSet(key, 0) = value`, and `map.get(5)` was an error for every map whose
keys were not `i32`, because a plain number became an `i32` first.

## Decision

`{ x, y }` is a pattern wherever `(a, b)` is one. `map[key] = value` calls `set`.
Type parameters can have defaults, and `get<Q = K>` uses one for its key. Fields can
have default values as well.

## Reasons

- Patterns leave out the type of the struct. The compiler knows it, and people who
  come from TypeScript write it like this already.
- Fields that are not mentioned are ignored without a mark such as `..`. Adding a field
  to a struct then breaks no program that only reads others.
- `set` is only used for types that also have `at`. Before, `x[key] = value` was only
  possible with `atMut`, which cannot add an entry.
- Reading a missing key stops the program, like an index out of bounds. A default
  value or `null` would hide mistakes, and `get` exists for the other case.
- A default for `Q` solves the problem of plain numbers for every library, not only
  for `Map`.
- Default values of fields replace functions that only fill in settings. They follow the
  rules of default values for parameters. A struct still has no hidden constructor.
