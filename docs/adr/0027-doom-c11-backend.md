# 0027 Emit a C11 translation unit from the DOOM compiler

`doomc emit --kind c-source INPUT -o OUTPUT.c` lowers checked source to
the compiler's internal DLI register stream and translates that stream
into C11. The C emitter reads only the stream produced during the same
invocation. The Rust host continues to verify external DLI artifacts
used by its own native backends.

The emitter accepts a DOOM `main(): i32` or a library without an entry
point. It supports scalar registers, internal calls, relative imports, control flow,
checked arithmetic and casts, stack array indexing, and literal stdout
lines. It names functions and labels by numeric ID. Register types retain
their checked width even though C temporaries share an `int64_t`
representation. Signed arithmetic uses GCC or Clang overflow builtins.
Division, remainder, narrowing, and array access explicitly enforce DOOM
traps. Literal output is represented as byte values in C.

C imports and exports use the existing scalar ABI for `i32`/`c_int`,
`i64`, and `void` results. Generated C identifiers use numeric IDs and
assembler labels carry the external symbols. The preamble selects the
Mach-O or ELF symbol prefix. The emitter reserves its helper names and
stdout symbols and validates names before quoting them. A library can
be linked with a C caller that provides the imported symbols.

Source and locked packages can request C output. The host C toolchain
compiles and links the translation unit. Programs that use buffers or
program arguments include the shared `doom_runtime.h` header and link
with `runtime/bytes.c`. Buffer and legacy file registers use typed C
pointers. Stream tokens use the runtime's signed integer representation.
The executable wrapper initializes arguments before entering DOOM code.
For programs using checksum intrinsics, compile the runtime with
`-DDOOM_SHA256` and add `-lcrypto` on Linux. Internal structs return as C
structs of scalar register values. Four-lane integer SIMD operations use
portable lane-by-lane C with wrapping and bitwise semantics.

The emitter preflights every section before creating a new output file.
It then streams the preamble, declarations, function bodies, and entry
wrapper in order. Each section must fit in a 1 MiB buffer. The full
translation unit can exceed that size. The input DLI must still fit in
its bootstrap buffer. When section rendering fails, the diagnostic names
the section and identifies the function for a declaration or body. A
host write failure after file creation can leave a partial file.
