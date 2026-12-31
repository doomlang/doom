# 0063 WebSockets on the async server

## Context

WebSockets needed a connection and a thread of their own. An application with
`std/http` could not answer some requests with a page and others with a WebSocket.

## Decision

- `Response.upgrade(run)` is a response that gives the connection to a function. It is
  not limited to WebSockets, and handlers keep their simple form: a request comes in, and a
  response goes out.
- The function must be safe for threads, because a `Response` is. What a connection shares
  with others therefore lives in an `Arc`.
- For that reason `WebSocketSender` works from every thread. It adds to a queue, and a task
  of the connection writes. Sending to many clients never waits for the slowest one.
- A queue holds 16 MiB. A client that is slower than that loses its connection, since the
  memory of a server must not depend on it.
- `upgradeWebSocket` compares the headers "Origin" and "Host". Browsers send cookies along
  when any website opens a WebSocket, and the protocol leaves this check to servers. It is
  easy to forget, so leaving it out has a name of its own.
- `receive` asks a silent client for a sign of life after a minute. Connections that broke
  without a word would stay open forever otherwise.

## Consequences

- WebSockets over HTTP/2 do not exist here. Browsers use HTTP/1.1 for them if a server does not
  offer the other way.
- `await` had to release a finished future at once. The loop that reads messages could not
  send an answer before, because the future still borrowed the socket.
