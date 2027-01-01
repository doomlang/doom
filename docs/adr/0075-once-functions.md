# 0075 Functions that run once

## Context

A closure could never give away a value that it owned, because nobody knew how often it
would be called. But many functions call theirs only once: a new thread, a job in a queue,
the start of a WebSocket. A server that accepts a connection wants to pass it to a thread,
and had to hide it in a `Mutex<TcpStream | null>` to take it out again.

## Decision

- `once (A) => B` is a function type. Calling such a function moves it, so the existing
  rules about moved values make a second call an error.
- A closure that is passed where a `once` function is expected can move what it owns. It
  still says `move` itself, since that decides what happens to the variables around it.
- Every function converts to a `once` function, also one that borrows, so `option.map` and
  `cell.update` can take it. Their closures look the same as before, and only one that gives
  something away needs `move`.
- `move once (A) => B` owns what it uses, as `move (A) => B` does. Fields, results, and other
  threads need that. Only functions that own their captures, or have none, convert to it. The
  exception is a `move` function whose result could refer to what it owns, such as a `str`,
  because that ends with the call.

The compiler lowers the closure once to see whether it gives anything away. Only then does
the body start by moving all captures into local variables, and the closure forgets them.
Everything that is known about local variables, such as what was moved in which branch,
then applies to them without new rules. Destroying the closure afterwards, or without a
call, still destroys each value exactly once.

Rust infers this from the body of each closure (`FnOnce`). Here the receiver decides, which
keeps the message at the closure: it says that the function can run more than once.

## Consequences

- `Thread.start`, `inThread`, `Workers.run`, `Response.upgrade`, and `upgradeWebSocket` take
  `move once` functions. `Option`, `Result`, `Cell`, and the locks take `once` functions. Programs that pass closures to them stay as they are.
- A variable with a `once` function in a struct field has to be taken out first, as with
  `job.work.take()`.
