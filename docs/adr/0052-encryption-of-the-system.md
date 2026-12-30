# 0052 Take encrypted connections from the system

## Decision

`std/tls` uses the library of the system for both ends of a connection:
Secure Transport on macOS, Schannel on Windows, and OpenSSL (1.1, 3, or 4)
elsewhere. They are loaded when the first connection starts. The runtime gives
them bytes and takes bytes, so the same code serves blocking and async
connections.

A server takes a certificate and its key as PEM text. A client can name the
only certificate that it accepts, which is what tests and private networks need.

## Reasons

- An own implementation of TLS would need years of reviews.
- Systems update these libraries and know the certificates that people trust.
- Programs that never encrypt stay small and need nothing installed.

## Consequences

- What is possible differs. Secure Transport ends at TLS 1.2 and never
  offers a protocol as a server, so servers on macOS speak HTTP/1.1.
- WASI has no such library and no encrypted connections.
- The code for Windows compiles, but no test has run it: Wine cannot start the
  service that Schannel needs in our test system.
