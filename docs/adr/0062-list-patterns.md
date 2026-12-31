# 0062 Patterns for lists

## Context

Command line arguments, split lines, and tokens are lists where a few elements decide
what happens. Checking the length and then each element by its index is long, and every
index can panic.

## Decision

- `[a, b]`, `[first, ..rest]`, and `[first, .., last]` are patterns for everything that can
  be viewed as a slice. Text is left out, since its bytes are rarely what is meant.
- Names are always references, for arrays too. Elements cannot move out of a list, and
  loops work in the same way.
- For `match`, every length up to the longest pattern is a case, and all longer lists are
  one more. The compiler names the length that is missing.
- The borrow checker tells elements with different constant indices apart. Without this,
  `[a, b]` could not change both. Indices from the end stay unknown, because `[a, .., b]`
  and an index from another place could mean the same element.

## Consequences

- `const [a, b] = pair;` was left out here, and [0064](0064-array-patterns.md) adds it for
  arrays, whose length is part of the type.
