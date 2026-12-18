# Implementation status

## Completed

- M0 to M2. A Rust workspace, source diagnostics, the scalar frontend, name and
  type checking, typed register lowering, verification, and a bounded VM.
- M3. Cranelift host objects and executables, checked arithmetic, scalar C
  imports and exports, generated headers, and relative named imports.
- M4 subset. Copyable scalar structs, local read-only slices, while loops,
  owned files, byte I/O on both backends, std/ascii, and CLI inspection commands.
- M5 foundation. Growable owned byte buffers and nonescaping shared and
  exclusive buffer borrows. VM and native programs accept runtime arguments
  and can open UTF-8 paths built at runtime. The native executable linker
  bundles a small C buffer runtime where needed.
- DOOM compiler port. The buffered lexer and parser validate source and emit
  a postorder syntax arena. The DOOM-written emitter consumes that arena for
  single-function straight-line i32 programs. It folds constant-only returns,
  lowers integer local bindings and assignments, and produces bytecode that
  executes in the bootstrap VM.

## Local validation

- Formatting and Clippy passed with warnings denied, with and without the
  native backend. The C runtime passed C11 syntax checks with warnings denied.
- Debug and release passed 49 tests. The configuration without the native
  backend passed 43. The DOOM and Rust parsers agreed on the shared fixtures,
  including the parser source and malformed input. VM and native builds of
  the DOOM emitter produced identical artifacts for the emission corpus.
- Rust 1.88.0 and Linux x86-64 all-targets checks passed. Native execution and
  C interoperability were tested on macOS ARM64. Linux linking and execution
  still require a Linux host or the configured Ubuntu workflow.

## Limits and next gates

Native object-only output with growable buffers needs an external runtime
linking contract. Borrowing applies only to buffers and is call-scoped.
The parser has nesting and bounded arena limits, and reports the first error.
The DOOM emitter rejects functions with parameters, imports, calls, multiple
functions, control flow, and types outside its straight-line integer subset.

The DOOM compiler cannot compile its own source yet. Next comes module and
function resolution, general typing, and control-flow lowering in DOOM.
The M5 exit gate remains successive DOOM compiler generations that rebuild
the compiler and pass the shared semantic suite.
