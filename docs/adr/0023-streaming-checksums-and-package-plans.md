# 0023 Stream release checksums and generate locked package plans in DOOM

DVM 20 adds a verified SHA-256 instruction that accepts a readable
buffer of checksum parts and a distinct writable output buffer. Each part
has a one-byte tag, a little-endian u32 payload length, and its payload.
Tag 1 hashes literal bytes. Tag 2 streams a regular file. Tag 3 streams
a regular file after hashing its little-endian u64 length. The two file
tags carry UTF-8 paths, and an operation accepts up to 16 MiB of file
contents in total. Tag 3 limits each file to 1 MiB. The descriptor itself
is subject to the 1 MiB buffer limit.

The VM uses the existing Rust SHA-256 library. Native builds use
CommonCrypto on macOS and OpenSSL EVP on Linux. Both use 8 KiB chunks
and append a digest only after every part succeeds. Registry discovery
and component ordering stay in DOOM. A release contributes its existing
domain prefix and path frames, followed by the corresponding length-framed
files. The VM charges fuel for the descriptor and file contents.

`doomc plan-package DIRECTORY OUTPUT [REGISTRY]` reads the canonical
version 1 lockfile. It uses pinned versions from scoped lock edges, resolves
the graph, recomputes manifest and registry digests, and compares its rendered
lockfile against the original before publishing. The plan includes
canonical roots and entry files, aliases, and the registry file lists
from the same traversal used to compute the release digest. The writer
uses the existing DPM version 1 format, with payload offsets allocated
during graph traversal. Its layout need not match Rust's payload offsets.

The DOOM compiler verifies the plan's path boundaries before publishing
it. Regenerate the plan to check edits made after export. The DOOM
generator requires the package metadata subset it can parse and a fresh
output path. Registry paths are passed explicitly when needed.

`doomc pkg graph` renders the same verified in-memory plan without
writing a DPM file. Array positions carry package IDs, and each
package maps its scoped import aliases to those IDs. This preserves
the compiler's resolution when identical aliases have different meanings
in different packages. The report includes host paths and is intended
for local inspection and tooling. The CLI completes validation and
serialization before writing the JSON document to stdout.
