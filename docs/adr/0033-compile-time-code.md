# 0033 Interpret checked instructions at compile time

## Decision

`comptime` blocks run in an interpreter for the same checked instructions that
the backend translates. Generic code, methods, collections, and closures work
unchanged. The result is written into the program as constant data.

Compile-time code cannot reach files, the clock, the network, or C functions.
It stops after 200 million steps, 256 MiB of memory, or 400 nested calls.
Sizes and layouts are those of the target.

`std/reflect` lists the fields and cases of a type at compile time. `Clone`,
`Display`, `Equal`, `Ordered`, `Hashable`, and `ToJson` get their methods from
the compiler when a type declares them without a body.
