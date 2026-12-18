# Implementation status

## Completed

- M0 to M2. A Rust workspace, source diagnostics, the scalar frontend, name and
  type checking, typed register lowering, versioned bytecode, verification,
  and a bounded VM. Fibonacci returns 55 from source and bytecode.
- M3. Cranelift host objects and executables, checked arithmetic, scalar C
  imports and exports, and generated headers. Apple Clang tests cover calls
  in both directions. Local relative named imports work across both backends.
- Approved M4 subset. Copyable scalar structs with typed fields, imports,
  parameters and returns. Immutable i32 arrays and read-only local slices
  with bounds checks. While loops. Owned std/fs handles with move checking,
  block cleanup, byte reads, and create-new writes in both backends. A
  std/ascii module written in DOOM. CLI help, versions, token and IR listings.
- Initial compiler port. The Rust bootstrap builds and runs a DOOM-written
  token scanner. Native and VM tests compare it with the Rust lexer on a
  shared corpus, including the scanner source itself.

## Local validation

- Formatting and Clippy passed with warnings denied, with and without
  Cranelift. Debug and release each passed 41 tests. The no-default-features
  suite passed 35 tests.
- Rust 1.88.0 and Linux x86-64 all-targets checks passed. Native execution,
  filesystem parity, and C round-trip tests ran on macOS ARM64. Linux linking
  and execution still need a Linux host or the configured Ubuntu CI workflow.
- Mutation tests exercised 2,048 variants each of source and bytecode. No
  compiler performance measurements have been taken.

## Limits and next gates

Structs contain primitive fields. Slice storage is fixed sized, lexical and
read-only. File paths are literals. Ownership analysis covers file moves
within a block, with no escaping resources, general references, or
user-defined destructors. Native code uses the host C toolchain and libc.
The numeric defaults, bytecode compatibility policy, public C ABI expansion,
licensing, and branding remain open.

The DOOM scanner emits token categories. The Rust bootstrap still provides
full lexical validation and all later compiler passes. For M5, define growable
owned byte storage, runtime paths and call-scoped borrows, then port full
tokenization, parsing, semantic analysis, and bytecode emission. The
self-hosting gate remains a DOOM-built compiler compiling a successive
generation and passing the same semantic tests.
