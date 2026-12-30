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
  Its CLI reads arguments with `std/bytes` and writes diagnostics with `std/io`.
- Both compilers support `break` and `continue` with scoped resource cleanup.
- M6 initial optimized native scope. Release builds run a shared block-local
  SSA pass before native lowering. Clang/LLVM is the release default and
  supports LLVM IR inspection and ThinLTO on supported linkers.
- Both compilers specialize explicit generic calls, including imported and
  recursive templates, and check each instance. Both lower four-lane
  integer SIMD. The VM uses a scalar implementation and the native
  backends use vector operations.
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

- The DOOM-written compiler lowers local const `i32` arrays and read-only
  slices, with checked indexing and evaluation order covered by parity tests.
- Seven source standard-library modules cover buffer operations, ASCII text,
  checked decimal conversion, POSIX paths, bounded file I/O, growable
  signed integer vectors, and binary hex. The file-summing CLI combines
  bounded reads, text and numeric conversion, and argument handling.
- The DOOM compiler accepts `--std-dir` to resolve source standard modules.
  Syntax and import failures report the affected file. Invalid import
  paths and missing standard-library configuration point to the import
  literal by byte offset. Function
  lowering failures report the affected function's location.
- The Rust driver accepts verified `.dvm` inputs for native executable builds.
  The bootstrap test builds stage 3 bytecode into a native compiler and
  compares that compiler's stage 4 bytecode against stage 3.

- Both compilers support recoverable bounded reads, exclusive writes, and
  canonical paths. The DOOM compiler uses them for source loading, imports,
  and artifact creation. The standard library exposes recoverable file
  helpers and source modules for UTF-8 and CSV.

- The DOOM-written compiler validates scalar C signatures and unsafe calls.
  It emits native link IR for the Rust driver, which verifies the ABI,
  generates C headers, and builds through Cranelift or LLVM.
- The Rust driver exports validated locked package plans. The DOOM module
  loader resolves scoped aliases, verifies relative import boundaries, and
  enforces registry file lists. A test builds a package with a C export
  through both native backends.
- `std/binary` reads and writes unsigned 16-bit and 32-bit words in either
  byte order. The DOOM package plan checker uses it for bounded decoding.

- The DOOM compiler validates manifest and lockfile structure through
  `validate-package`. It checks root metadata agreement and graph topology.
  It checks direct dependency version requirements and root manifest
  freshness, with optional checksum verification of all supplied manifests.
- `std/semver` validates, matches, and orders versions. The DOOM CLI selects
  the highest matching candidate and `std/checksum` exposes SHA-256.

- DOOM discovers candidate directories, generates deterministic version 1
  lockfiles for path, version-directory, and filesystem-registry graphs,
  and verifies registry release checksums through streaming file reads.
  `std/files` provides checked directory listing and entry decoding.
- The DOOM compiler generates locked package plans, preserves pinned
  selections, and verifies manifest and release checksums before export.
  `std/checksum` hashes files and ordered byte and file parts.

- DOOM package manifests accept dotted keys, dependency subtables, escaped
  keys and values, and multiline strings. `std/toml` provides the string
  decoder. The grouped `doomc pkg` CLI supports locking, plan generation,
  verification, checking, and emission. Explicit re-locking uses
  `std/files.writeFileAtomic`.

- `doom pkg build --compiler` uses the DOOM frontend for locked native
  builds on both backends. `doom pkg publish --compiler` stages and checks
  registry releases in DOOM before host installation. `std/files` provides
  recoverable directory creation for the staging path.

- `std/json` parses complete documents into source-range trees and provides
  checked UTF-8 JSON string encoding and decoding. `doomc pkg graph` prints
  the verified compiler package plan as JSON.
- Both compilers support recoverable streaming handles in DVM and DLI 23.
  A parity test copies 1.2 MB through the VM, Cranelift, and LLVM.
  The DOOM compiler reads its own source through these chunk operations.
  `std/files.copyFileNew` uses the same streams for bounded-memory copies
  into a new destination. VM and C11 tests check large and empty files,
  invalid chunk sizes, missing sources, and existing destinations.

- The DOOM-written C11 backend emits executables and libraries with scalar
  C linkage, internal struct returns, portable SIMD, and bootstrap runtime
  operations. It streams its own compiler translation unit to the host C
  toolchain. The resulting compiler reproduces that translation unit.
- `tools/bootstrap-c11.sh` builds from a C11-capable native or DVM seed,
  verifies that the resulting compiler reproduces the same C, and emits
  portable bytecode. An optional reference checks the bytecode before publication.
  The self-host test supplies its VM-generated compiler as that reference
  and also runs the seed in the VM when native support is disabled.
- C11 function emission indexes opcode offsets and branch targets together,
  then reuses that table to render labels and instructions. The emitter
  names conflicting symbols and failed sections before creating an output
  file. Section failures in a function declaration or body include its name.
  Function bodies stream in chunks and can exceed 1 MiB. A parity fixture
  checks forward and backward branches across those chunks.
- A self-host test emits C11 from link IR above 950,000 bytes. It also
  checks that exceeding the aggregate artifact limit produces a source
  diagnostic before the compiler opens the output.
- The DOOM-written `check` and `emit` commands accept options in any order
  relative to the input. They reject duplicate options and accept `--` before
  a path beginning with a dash.
- `std/binary` supports signed 16-bit, 32-bit, and 64-bit words in either
  byte order. The C11 emitter uses the signed little-endian readers for
  its DLI offsets, operands, and constants.
- `std/varint` reads and writes canonical LEB128 using the signed and
  nonnegative `i64` ranges for signed and unsigned encodings respectively.
- Both compilers support UTF-8 literal appends in DVM and DLI 24.
  `std/base64` encodes and decodes canonical padded base64. `std/uri`
  handles percent encoding and decoding of URI components.
- Rust semantic checking, Cranelift lowering, and VM host-file routines
  have separate modules. DOOM expression and statement lowering and CLI
  command implementations also reside in separate modules.

## Limits

The DOOM-written compiler emits portable bytecode, scalar C link IR, and
C11 for executables and libraries. Its C11 backend requires a host C
toolchain and bounds the input DLI and each emission chunk to 1 MiB.
The Rust driver supplies
the verifier, VM, Cranelift and LLVM backends, header generation, and the
reference package driver. The DOOM package commands
support a subset of TOML, and checksum part descriptors are limited to
1 MiB.
The DOOM compiler resolves imports from an exported plan and uses the
registry validation performed when the plan was generated.
Function-body diagnostics point to the declaration and declaration-level
errors report the failed phase. Located diagnostics report one-based lines
and byte columns using `std/text.linePosition`. The DOOM compiler limits
project source bytes and its syntax arena
to 1 MiB each and diagnoses either limit before a buffer overflow. The
current maximum size of a `ByteBuffer` is 1 MiB. The runtime
still traps on I/O errors in the legacy owned-handle API. Recoverable
streams report open and chunk errors. Scope cleanup closes their handles
and does not report close errors. General allocation, richer strings and
collections, networking, and threading remain open. Native object-only
output using the bootstrap runtime still needs an external linkage contract.
Cross-block SSA optimization, generic inference, and interface constraints
remain open.

## Validation

- Debug and release each passed 116 tests. The VM-only configuration passed
  102, including a reproducible native C11 bootstrap from a bytecode seed.
- The rebuilt macOS ARM64 `doomc` was compiled from C11 emitted by a
  DOOM seed. It reproduced its own C translation unit and matched
  the reference bytecode. The rebuilt compiler emitted the same C for
  Fibonacci as the previous compiler. The native and VM compiler
  generations also matched on C output for the large-body fixture. The
  integration suite checks C linkage and runtime behavior, including
  struct returns, streams, and SIMD traps.
- The reproducibility test compares complete stage 2, stage 3, and native
  stage 4 outputs when native support is present. It runs the Rust
  bootstrap and both DOOM-written generations on the same fixtures,
  including source library modules.
- The LEB128 regression checks canonical encodings, range limits, rejected
  encodings, and buffer rollback on both the VM and C11. The C11 build
  also matched an independent encoder on 1,381 boundary and seeded random values.
- The [release staging tool](tools/stage-release.sh) built a macOS ARM64
  candidate with the Rust driver, native and portable DOOM compilers,
  standard library, runtime, and examples. Release staging now seeds the
  C11 build with DOOM bytecode produced by a DOOM compiler running in the VM.
  The bundle smoke test verifies
  versions, native and VM execution, bytecode parity, runtime linkage,
  a bidirectional scalar C ABI example, and a locked package build from
  outside the source checkout.
- The same staging and relocated archive smoke checks passed on Debian
  13 x86-64 under QEMU, using Rust 1.88.0, GCC 14.2, and Clang 19. The
  Linux release suite passed 115 tests. The DOOM compiler generated
  identical C11 and bytecode on macOS and Linux at revision `0cff27a`.
  The Debian candidate's Rust binaries reference glibc 2.39 symbols and
  its native DOOM compiler links to `libcrypto.so.3`. Older Linux
  distributions need a separate compatibility check.
- Debian 12 ARM64 passed 115 release tests and the relocated bundle smoke
  checks under hardware-accelerated QEMU. Cranelift and LLVM both emitted
  native AArch64 executables. The release manifest reports the build host's
  glibc version and the highest glibc symbol version imported by each binary.
  The Debian 12 ARM64 bundle imports symbols through glibc 2.34, and its
  compiler reproduced the same C11 and bytecode as the macOS ARM64 build.
- `std/path` provides lexical parent ranges and directory-prefix lengths.
  The DOOM module loader uses the prefix helper and reports a resolved
  standard-library path over 4096 bytes at the import site.
- `std/utf8.firstInvalidOffset` locates malformed sequences. The DOOM
  compiler uses it across root and imported sources and distinguishes
  encoding errors from grammar errors. A native C11 test matched an
  independent decoder on 10,003 cases.
- Release staging builds the driver and DOOM compiler from an archived
  Git revision and packages sources from that same snapshot. The
  destination is created after the candidate passes smoke tests. The
  macOS ARM64 and Debian 12 ARM64 bundles built at `2ff5366` passed smoke
  tests and produced identical portable compiler bytecode.
- Rust formatting, Clippy, Rust 1.88.0 compatibility, and C11 runtime
  syntax checks passed.
- The default VM budget is 10 million instructions. Compiler regeneration
  uses a larger explicit budget. The C11 bootstrap script defaults to
  2 billion instructions when running its seed in the VM.
- Development host and native test execution are macOS ARM64. Linux x86-64
  passed a cross-target compilation check. ThinLTO was tested locally with
  Apple Clang and the macOS linker.
