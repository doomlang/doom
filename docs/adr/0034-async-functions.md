# 0034 Turn async functions into state machines

## Decision

An `async` function returns `Future<T>`, which owns its state and does nothing
until it is polled. Locals that live across an `await` are stored in the
future. Destroying an unfinished future destroys them, which is how
cancellation works. References may live across an `await`, under the usual
borrow rules.

The language only defines `Future`. The executor, timers, and sockets are a
library, `std/async`, so programs without them contain no trace of one.
It runs tasks on one thread and waits with `poll`.
