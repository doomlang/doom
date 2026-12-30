# 0050 Wait with event queues in async programs

## Decision

An executor of `std/async` waits with epoll on Linux, kqueue on macOS and the
BSDs, and poll elsewhere. The runtime hides the difference behind a queue of
task numbers. A task asks for one event of a socket at a time, and the queue
forgets the wish after reporting it.

Futures can also ask their context for a `Waker`, which continues the task
from any thread. `Signal` and `Workers` build on it. Futures that say nothing
about what they wait for still run again after other tasks made progress, as
before.

One executor stays on one thread. Servers that need more processors run one
executor on each and share the listener.

## Reasons

- Polling every socket of every task for each event costs time that grows
  with the number of open connections.
- One event at a time needs a system call more than edge triggers, but a
  closed socket whose number is used again cannot confuse the queue.
- Executors that move tasks between threads would force everything that lives
  across an `await` to be safe for threads. Most programs do not need that.
