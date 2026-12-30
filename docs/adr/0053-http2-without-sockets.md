# 0053 Keep HTTP/2 apart from sockets

## Decision

`std/http2` turns bytes into requests and responses and back, and never reads
or writes a connection. `std/http` moves the bytes. Servers offer HTTP/2 on
encrypted connections and accept it on plain ones when the client starts with
it. Clients use it when `http2` is set.

Clients that open and cancel streams, or send frames that change nothing, use
up a budget that only finished responses refill. The connection ends when it
is empty.

## Reasons

- Without sockets, tests can cut the bytes anywhere, and blocking and async
  code share the engine.
- A client gains from HTTP/2 when it sends many requests at once. One request
  at a time is a little faster with HTTP/1.1, so that stays the default.
- The budget covers rapid resets, floods of pings and settings, and empty
  frames with one rule.

## Consequences

The conformance test `h2spec` passes all 145 cases on an encrypted connection.
On a plain one it passes 144, because bytes that do not start HTTP/2 get an
answer in HTTP/1.1. There is no server push and no use of priorities, which
browsers have given up too.
