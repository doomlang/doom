# 0018 Return statuses from bounded file operations

`std/fs.tryReadFile(path, limit, output)` reads at most `limit` bytes and
appends them to an owned or exclusively borrowed byte buffer. The operation
uses a distinct readable path buffer. It restores the original output
length on an OS error, allocation failure, or file-size overflow, including
when an earlier chunk was read successfully. A negative limit or a limit
greater than the remaining space in the 1 MiB buffer is invalid input.

`std/fs.tryWriteFile(path, input)` creates a new file exclusively and writes
the bytes from a readable buffer. A destination that already exists is
preserved. An error after creation can leave a partial file. Successful
writes do not imply durability. Path buffers contain 1 to 4096 UTF-8 bytes
without NUL.

`std/fs.tryCanonicalPath(path, output)` appends the canonical absolute path
of an existing filesystem entry. It uses a distinct writable output buffer
and preserves its contents on failure. The DOOM compiler uses this operation
during module discovery so missing sources and imports receive diagnostics.
It also uses recoverable reads and writes for source files and emitted bytecode.

| Status | Meaning |
|---:|---|
| 0 | Success |
| 1 | File or parent missing |
| 2 | Destination exists |
| 3 | Permission denied |
| 4 | Invalid path buffer or read limit |
| 5 | Read limit exceeded or canonical path will not fit |
| 6 | Other I/O or allocation failure |

DVM version 16 reserves opcodes 30 and 31 for reads and writes. Version 17
adds opcode 32 for path resolution. The
verifier checks initialized buffers, rejects a shared or aliased read
destination, and requires an `i32` status register. Reads and writes close
their handles before returning. The VM charges fuel for bytes read and
reserves fuel for writes before performing them. Resource exhaustion from
the VM instruction budget remains a trap.

The existing owned `File` operations retain their trapping interfaces.
The bounded API does not expose a handle whose validity would depend on
a status code. [Recoverable file streams](0026-recoverable-file-streams.md)
provide a separate scoped streaming API. Language-level result types
remain open.
