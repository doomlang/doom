# Implementation status

See the [roadmap](ROADMAP.md) for milestone checkpoints and progress.

## Completed

- M0 to M2. A Rust workspace, source diagnostics, the scalar frontend, name and
  type checking, typed register lowering, verification, and a bounded VM.
- M3. Cranelift host objects and executables, checked arithmetic, scalar C
  imports and exports, generated headers, and relative named imports.
- M4 subset. Copyable scalar structs, local read-only slices, while loops,
  owned files, byte I/O on both backends, std/ascii, and CLI inspection commands.
- M5 initial self-hosting. The DOOM-written compiler parses its own source,
  resolves relative modules and function signatures, checks primitive and
  nominal types, and lowers typed calls, local scopes, and control flow.
  The VM and native runtime supply growable byte buffers, scoped shared and
  exclusive borrows, checked patches, and canonical runtime paths.
- The Rust bootstrap builds stage 1. Stage 1 emits stage 2 as bytecode, and
  stage 2 emits a byte-for-byte identical stage 3. Those generations also
  produce matching bytecode for recursion, modules, struct imports and
  buffer-borrow, loop-control, and SIMD fixtures. The test starts with native stage 1
  when available and uses VM stage 1 in the VM-only configuration.
- The DOOM-written compiler has `check`, `emit`, `--help`, and `--version`.
  Its CLI uses `std/bytes.argCount` and literal-only `std/io.println`.
- Both compilers support `break` and `continue` with scoped resource cleanup.
- M6 initial optimized native scope. Release builds run a shared block-local
  SSA pass before native lowering. Clang/LLVM is the release default and
  supports LLVM IR inspection and ThinLTO on supported linkers.
- The Rust compiler specializes explicit generic calls and checks each
  instance. Both compilers lower four-lane integer SIMD. The VM uses a
  scalar implementation and the native backends use vector operations.
- The [native benchmark](benchmarks/README.md) records measured stage 1 build
  and rebuild times.

- The Rust lexer uses SIMD-dispatched search for long comment bodies. The
  scalar reference is available via the `scalar-lexer` Cargo feature.
  See the [lexer benchmark](benchmarks/README.md#lexer-comment-scanning).
- M7 caches portable bytecode across Rust compiler invocations. Cache tests
  compare clean output after transitive edits and symlink retargeting and
  cover corrupted entries and stale diagnostic prevention. Unchanged source
  files reuse cached tokens after edits elsewhere in the project.
- Checked functions lower in parallel on larger projects, with deterministic
  function order and bytecode. Semantic checking and native code generation
  still run serially.
- The VM-only bootstrap compares cold, warm, and clean stage 1 bytecode
  before using the cached compiler to regenerate later stages.
- The DOOM-written compiler checks and emits library modules without a
  `main` entry point and parses modules directly into its shared syntax arena.

- M8 adds optional wgpu/WGSL source trivia classification for the Rust
  bootstrap. On macOS ARM64, GPU and CPU checks of the compiler project
  produced identical bytecode. Auto mode defaults to CPU and supports opt-in
  per-invocation calibration with `DOOM_GPU_MIN_BYTES`. GPU failures in
  automatic mode retry on CPU for the remainder of the invocation.

- M9 supports local path packages and locked SemVer selection from local
  directories. Locked packages can be checked, run in the VM, emitted as
  portable bytecode, or built using either native backend. The Rust driver
  publishes validated releases to a shared-filesystem registry and locks
  their source checksums.
- The DOOM-written compiler now reports oversized project sources before
  overflowing its combined source buffer. It preserves runtime traps for
  arithmetic in constant return expressions and retains only import roots
  during module discovery.

- The Rust driver exposes a conservative indentation formatter and a stdio
  language server with unsaved-document diagnostics and formatting edits.
- The syntax-tree utility compiles with the DOOM-written compiler and emits
  the same syntax tree as the Rust-built utility.

- `std/io.printBytes` writes byte buffers to stdout in the VM and both
  native backends. Both compilers support it. The DOOM CLI example is
  included in the successive-generation bootstrap tests.

## Limits

The DOOM-written compiler emits bytecode for its bootstrap subset. C
interoperability, generic specialization, arrays and slices, and native
compilation still rely on the Rust compiler. Rust also provides the VM used to execute the self-hosted
bytecode. The DOOM compiler reports a status code for semantic errors, and
its syntax checker reports the first error offset. Native object-only output
using the bootstrap runtime still needs an external linkage contract.
Cross-block SSA optimization, generic inference, and interface constraints
remain open.

## Validation

- Debug and release each passed 84 tests. The VM-only configuration passed
  72, including its own reproducible compiler bootstrap.
- The reproducibility test compares complete stage 2 and stage 3 artifacts
  and runs both generations' output on the same fixtures. A separate local
  run rebuilt stage 4, matched it byte-for-byte against stages 2 and 3,
  and compiled Fibonacci and SIMD with stage 4. The resulting programs
  returned 55 and 42.
- Rust formatting, Clippy, C11 syntax validation, and the Rust 1.88.0
  compatibility check passed.
- The default VM budget is 10 million instructions. The bootstrap test opts
  into a larger explicit budget for compiler regeneration.
- Development host and native test execution are macOS ARM64. Linux x86-64
  passed a cross-target compilation check. ThinLTO was tested locally with
  Apple Clang and the macOS linker.
