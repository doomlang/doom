# Implementation status

## Completed

- M0 project foundations and provisional bootstrap subset.
- M1 UTF-8 source loading, spans, source diagnostics, scalar lexical analysis,
  flat syntax arena, recursive-descent and Pratt parsing, symbol resolution,
  primitive type checking, and return-path validation.
- M2 typed register lowering, verification, versioned bytecode, and a bounded
  VM. Fibonacci returns 55 from source and from a serialized artifact.
- M3 Cranelift host object emission, C-driver linking, and checked native
  arithmetic. The scalar C ABI supports imports, exports, and generated
  headers. Apple Clang tests cover calls in both directions, including a C
  function calling back into a DOOM export and stack-passed arguments.
- Local source imports with explicit exports, canonical file deduplication,
  cycle diagnostics, and one root entry point. The same module graph feeds
  check, VM run, bytecode emit, and native build. Bytecode v2 preserves source
  file IDs and the entry index. The reader accepts v1 artifacts.

## Local validation

- Formatting, workspace check and build, and Clippy with warnings denied
  passed on macOS ARM64 with Rust 1.98.1. Clippy also passed with the native
  backend disabled.
- Debug and release each passed 31 tests. A build with default features
  disabled passed 27 tests. Mutation tests tried 2,048 variants each of source
  and bytecode.
- Rust 1.88.0 passed a workspace all-targets check. The Linux x86-64 all-targets
  check passed from macOS. Linux linking and execution await a Linux host or
  the configured Ubuntu CI workflow.
- Independent CLI smoke tests returned 55 for Fibonacci and 42 for the
  module example in both native and serialized bytecode modes. The native
  outputs were Mach-O ARM64 executables linked to the host system library.

## Limits and next steps

The backend builds for the host. Cross-target linking, shared libraries,
pointers, C aggregates, variadics, ownership, and unwinding are outside the
implemented subset. Native traps use the host trap mechanism. The VM's
explicit fuel and frame limits apply to bytecode execution. Modules support
relative file paths and named function exports. Package resolution, import
cycles, and global initialization await later milestones. Bytecode traps
report source IDs and byte offsets when no sources are loaded.

Run the Linux native and C round-trip tests on Ubuntu. For M4, specify data
layout, allocation, and the ownership subset before adding structs, slices,
and file I/O. Numeric defaults, artifact compatibility, licensing, and
public branding remain open for maintainer ratification. Performance has
not been measured.
