# 0076 Loops that wait

## Context

A server reads lines until the peer leaves, and a worker takes jobs until nobody sends any.
In async code, both needed `while ((await source.next()) is Some(item))`, which is easy to get
wrong and looks unlike every other loop. TypeScript and Python have a loop for this.

## Decision

- `for await (const item of source)` calls `source.nextAsync()` before each round, waits for
  the future, and ends at null.
- The method has a name of its own, because some types can do both. A `Receiver` gives its
  values to a thread with `next`, which blocks, and to a task with `nextAsync`.
- Any type with such a method works, as with `next` for ordinary loops. `AsyncIterator<T>` of
  `std/core/future` is the interface for generic functions.
- Nothing waits by accident: a loop over an async source without `await` is an error, and so
  is `for await` over a list or a range. Both messages say which one to write.

Channels are not split into one kind for threads and one for tasks. `sendAsync` and
`receiveAsync` are two more methods of the same `Sender` and `Receiver`, so a thread can send
to a task and the other way round.

## Consequences

- Each round of the loop can be a place where other tasks run.
- `receive` and a plain `for` over a `Receiver` still block the thread. In a task, that stops
  all other tasks of the executor.
