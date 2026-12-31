# 0061 Patterns in conditions with `is`

## Context

Looking at one case of an enum took a whole `match`, or a `const` and a comparison with
`null`. `while` could not take values from a queue without a `break`. Other languages
have `if let`, which only works in some statements and does not combine well with other
conditions.

## Decision

- `value is pattern` is an operator with the strength of `<`. It gives a `bool`, so it
  works everywhere, also with `&&`, `||`, and `!`.
- Names exist where the pattern certainly matched, by the same rules that already remove
  `null` from a type after a comparison. This includes the code after an `if` that leaves.
- Moving works like in `match`. A rule of its own for conditions would be one more thing
  to learn, and `&value` already says that a value is only looked at.
- `is` is not reserved. An expression can never be followed by a name, so `value is` has
  only one meaning, and programs with a variable of that name still compile.
- A pattern that is only a name is an error, since `x is y` looks like a comparison of
  two variables.

## Consequences

- The compiler turns such conditions into jumps instead of a `bool`. Each name then has a
  value on every path that can see it, and the borrow checker needs no exceptions.
- Temporary values of such a condition live as long as the statement, because the names can
  refer to them. That includes the guard of a lock, also in the `else` block.
