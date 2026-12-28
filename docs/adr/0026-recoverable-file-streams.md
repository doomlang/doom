# 0026 Add recoverable file streams with lexical ownership

`std/fs.tryOpenRead(path)` and `tryOpenWrite(path)` return an owned,
inferred `FileStream`. Paths use the same byte-buffer contract as the
[bounded I/O operations](0018-recoverable-file-operations.md). Write
opens create a file exclusively. A failed open creates an inert owner
carrying its original portable status. `streamStatus(stream)` returns
zero for a successful open or a positive status for a failed open.
Stream owners follow the existing lexical file rules, including moves
between const bindings in the same scope and automatic scope cleanup.

`tryReadChunk(stream, limit, output)` appends between one and `limit`
bytes, returns zero at EOF, or returns a negative portable status.
The limit must be positive and fit in the remaining writable buffer
capacity. A failed read leaves the existing buffer contents and length
intact. `tryWriteChunk(stream, input, start, end)` writes bytes from a
nonempty half-open range. It returns a positive count or a negative
portable status. Callers advance by the actual count on partial writes.
Both operations return the original open error for inert handles.
Invalid bounds return -4. The stream retains its open status after a
recoverable operation error.

Native code uses unbuffered descriptor reads and writes. The VM uses
host files and reserves fuel proportional to the requested valid chunk
before doing I/O. Both retry interrupted reads and writes. As with the
existing API, operations are synchronous. Scope cleanup closes a live
descriptor and releases an inert owner without closing anything. Scope
cleanup does not report close errors, and a successful write does not
imply durability.

DVM and DLI 23 add register tag 9 and opcodes 38, 39, and 42 through 44.
The verifier prohibits forging, copying, rebinding, escaping, or using
a moved owner and requires a writable buffer for reads. Legacy file
operations use their existing register type and bytecode.
