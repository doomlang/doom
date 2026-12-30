# 0042 A registry server in DOOM

Extends 0032, which left a hosted registry open. Replaced by
[0051](0051-registry-with-accounts.md).

## Decision

`registry/` is a server for packages. It stores archives and one JSON file per
package in a directory and needs no database. The operator creates users on
the command line, and only digests of tokens are stored. The first user who
publishes a name owns it. Versions are final and can be taken back, which only
keeps new packages from choosing them.

The server unpacks each archive, checks its manifest, and computes the same
checksum that `doom.lock` contains. The client compares downloads with it, so
a changed archive is noticed even when the server is not honest.

The server speaks HTTP behind a proxy that adds HTTPS. The client uses
`std/tls` for HTTPS, or `curl` where that is not supported, and sends tokens without encryption only to the same machine.

Open registration, signatures of publishers, and a public instance are not
part of this decision.
