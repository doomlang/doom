# 0070 Formats of values in templates

## Context

A table needed `` `${count.toString().padStart(6)} ${price.toFixed(2).padStart(8)}` ``. That is
long, and it creates four strings for one line.

## Decision

- `${value:>8.2}` has the same order as in Python and Rust: side, width, decimal places.
- Numbers stand on the right and everything else on the left, as in Python.
- The value is written first, and then the text in front of it moves. No other string is
  needed, and it works for every type with `Display`.
- There are no letters for other bases or signs. `toBase` and ordinary functions do that,
  and their result can have a width as well.
- The width is a plain number. `padStart` takes one that is only known later.

## Consequences

- `${a ? b : c}` keeps its meaning, since the colon of a format comes after the whole
  expression: `${a ? b : c:8}`.
- A new kind of format needs a change of the compiler, not only of a library.
