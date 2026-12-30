# 0029 Infer lifetimes and check borrows on instructions

Supersedes 0006 and 0007.

## Decision

Values that own something move, all others copy. `&T` is shared and `&mut T`
exclusive. The checker works on the instructions of a function. It follows
every borrow through assignments, calls, and branches, and a borrow ends after
its last use.

There is no syntax for lifetimes. For each function the compiler infers which
parameters its result can borrow from, and uses that at every call. Interface
methods, function types, and recursive functions assume that a result borrows
from every argument that could provide it.

Fields are destroyed after the `drop` method of a value, locals in reverse
order, and temporaries at the end of their statement.

## Consequences

- Changing the body of a function can change what its callers may do.
- `unsafe` permits raw pointers and calls to C. It does not turn off checks.
- Safety depends on the correctness of the checker and of the `unsafe` code in
  `std`. Neither has a formal proof.
