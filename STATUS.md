# Implementation status

## Completed

- M0 project foundations and provisional bootstrap subset.
- M1 UTF-8 source loading, spans, source diagnostics, scalar lexical analysis,
  flat syntax arena, recursive-descent and Pratt parsing, symbol resolution,
  primitive type checking, and return-path validation.
- M2 bootstrap execution gate. Typed register lowering, forward control flow,
  verification, versioned bytecode, and a bounded VM execute the Fibonacci
  fixture both from source and from a serialized artifact.

Development and verification ran on macOS ARM64 with Rust 1.98.1. The workspace
uses no external Rust crates. The CPU-only Ubuntu CI workflow is configured.

## Local validation

- Formatting, workspace check, build, and Clippy with warnings denied passed.
- Debug and release workspace tests each passed 17 unit and 4 CLI tests.
- A separate CLI smoke test returned 0 for Fibonacci check and emit, and 55
  for both source and artifact execution.
- No performance measurements or native backend validation have been done.

## Limits and next steps

The compiler handles one source module at a time. Lexing and semantic checking
currently stop at their first diagnostic. Parsing can recover at the next
function declaration. Unicode is accepted in comments. Identifiers are ASCII.
The supported syntax excludes loops, strings, aggregate types, imports, and
ownership constructs. Bytecode loaded from an artifact carries byte offsets
with no embedded source text.

Ratify the numeric defaults and artifact compatibility policy. Add fuzz
coverage and validate the bootstrap on Linux. For M3, verify Cranelift object
emission and target support, choose the first native target, and add VM/native
parity and bidirectional C ABI tests. Licensing and public branding remain
open before release.
