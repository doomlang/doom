# 0027 Emit a C11 translation unit from the DOOM compiler

`doomc emit --kind c-source INPUT -o OUTPUT.c` lowers checked source to
the compiler's internal DLI register stream and translates that stream
into C11. The C emitter reads only the stream produced during the same
invocation. The Rust host continues to verify external DLI artifacts
used by its own native backends.

The initial emitter requires a DOOM `main(): i32` and accepts scalar
registers, internal function calls, relative imports, control flow,
checked arithmetic and casts, stack array indexing, and literal stdout
lines. It names functions and labels by numeric ID. Register types retain
their checked width even though C temporaries share an `int64_t`
representation. Signed arithmetic uses GCC or Clang overflow builtins.
Division, remainder, narrowing, and array access explicitly enforce DOOM
traps. Literal output is represented as byte values in C.

Source and locked packages can request C output. The host C toolchain
compiles and links the translation unit. Unsupported IR, including C ABI
imports and exports, buffer and file operations, SIMD, and multi-register
returns, is rejected before creating an output file. The translation unit
must fit in a 1 MiB bootstrap buffer.
