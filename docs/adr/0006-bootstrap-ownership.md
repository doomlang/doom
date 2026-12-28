# Bootstrap values and ownership

The approved M4 subset uses nominal structs and copyable scalar fields. A
struct has one to 64 fields of type i32, i64, or bool. Initializers must supply
each field once and are evaluated in source order. Assignment and DOOM calls
copy their values. Structs can be imported with named imports when declared
with export. Fields of a local let binding can be assigned. Aggregate values
lower to contiguous scalar registers. This layout is internal to the bootstrap
calling convention. C aggregate layout, nested aggregates, and methods remain
pending.

Read-only slices are lexical views over immutable i32 arrays. Introduce an
array with a const binding and a literal of one to 1,024 elements. Introduce a
slice with a const binding annotated as []i32 and initialized from a visible
array or slice name. Both expose length and checked i32 indexing. The compiler
resolves the owner and length for each view. Indexing uses bounded register
ranges in the VM and addressable stack slots in native code. These borrows
cannot escape, be passed to functions, or be rebound. Mutable borrows,
sub-slicing, dynamic buffers, and general references remain pending.

The std/fs module supplies openRead, openWrite, readByte, and writeByte.
The M4 open calls took nonempty string-literal paths up to 4,096 bytes.
The [M5 ADR](0007-bootstrap-buffers.md) adds runtime paths. Relative
paths are resolved at runtime against the working directory. openWrite
creates a new file and fails if the destination exists. readByte returns
0 through 255 or -1 on EOF. writeByte requires an i32 in 0 through 255.
I/O errors trap. The VM uses host files, and native code calls host libc.

File handles are owned resources. They use inferred const bindings and can
move into another binding in the same lexical block. They cannot be copied,
rebound, passed, returned, or used after moving. File operations borrow the
handle only for the duration of a call. Lowering emits cleanup in reverse
binding order on block fallthrough and early return. The verifier checks
live file owners at joins and backward edges, and rejects returns that
leave owned files open. VM traps drop call frames and close their files.
Native traps terminate the process through the host mechanism.
[Recoverable file streams](0026-recoverable-file-streams.md) reuse these
ownership rules. General destructors and branching ownership transfers
remain pending.
