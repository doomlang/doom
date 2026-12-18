# Bootstrap byte buffers and runtime paths

`std/bytes` supplies newBuffer, argBytes, pushByte, pushI32LE, byteAt,
byteOrEof and byteLength. Each owner has at most 1 MiB of bytes and grows
on demand. A byte append accepts an i32 in 0 through 255. A word append
writes one signed i32 in little-endian order. byteAt checks both bounds.
byteOrEof returns -1 beyond the end and traps on a negative index. Allocation
and capacity failures trap.

An owned buffer uses an inferred const binding. It moves to another binding
in the same block and drops on block exit or return. A function parameter
can borrow it for the duration of a call as `&ByteBuffer` or `&mut ByteBuffer`.
A borrow can be reborrowed and cannot escape. A call cannot alias a buffer
with an exclusive argument. A shared buffer cannot be passed exclusively
or used for a write. The checker and bytecode verifier both enforce these rules.
In the VM an exclusive borrow temporarily transfers the owner slot to the
callee and restores it on return. Other reference types remain pending.

VM arguments follow the `--` separator of `doom run`. Native arguments are
the host executable's arguments. argBytes copies an argument using a zero-based
index that excludes the executable name. Missing or non-UTF-8 arguments trap.
std/fs accepts either a literal path or a buffer of 1 to 4,096 UTF-8 bytes
without NUL. The existing relative-path and create-new rules still apply.

Native executable builds that use buffers link a small C runtime. It allocates
and grows byte storage, validates paths and arguments, and frees owned buffers.
The native entry wrapper supplies argc and argv to the runtime. Cranelift code
uses the same verified operations as the VM. Native object-only output with
buffers is pending external runtime linkage.
