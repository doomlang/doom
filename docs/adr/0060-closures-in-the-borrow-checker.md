# 0060 Check captured variables like references, and `dyn` calls by implementation

Changes 0029.

## Context

The borrow checker ignored captured variables. A closure could store a reference to
a short-lived value in one, or change a list while a reference to an element was in
use. Calls through `dyn` had the opposite problem: everything passed to one stayed
borrowed as long as the object, even if no type kept it. They also did not notice
when a method gave a reference to a thread.

## Decision

- Inside a closure, every captured variable is a mutable reference that arrives with the
  call. Its summary contains the effects on them, which apply where the closure is
  made, because it can run at any time after that.
- A call through `dyn` has the effects of all methods in the method tables of the
  program. The compiler always sees the whole program, so there are no others.
- If a function that is used as a value lets a parameter escape, every call of a function
  with that type demands an argument that lives long enough. Few programs have such
  functions, and only those are checked a second time.

## Consequences

- Closures cannot keep references that they receive. The compiler does not know at that
  point how long those live. Iterators and loops do the same job.
- A new type behind an interface can make a call elsewhere an error, but only if it
  really keeps or shares an argument.
- Checking the compiler itself takes as long as before.
