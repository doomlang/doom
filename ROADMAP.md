# DOOM roadmap

**46 of 54 tracked checkpoints complete (85%). M6 is 8 of 8 complete (100%) within the initial scope.**

Percentages count the checkpoints listed here equally and are rounded to the
nearest whole percent. A checkpoint counts after implementation and validation
within its stated scope. These figures measure deliverable completion within the listed scope.
Milestone scope follows the
[language specification](DOOM_LANGUAGE_SPEC.md#14-roadmap-and-acceptance-gates).

| Milestone | Done | Verified checkpoints | Open checkpoints |
|---|---:|---|---|
| M0 Specification and foundations | 4/4 (100%) | MVP specification, Rust workspace, architecture records, automated checks | |
| M1 Bootstrap frontend | 5/5 (100%) | Spans and diagnostics, lexer, parser, name resolution, static typing of MVP fixtures | |
| M2 Bytecode and VM | 4/4 (100%) | Typed register IR, versioned bytecode, verification, recursive VM programs | |
| M3 Native and C ABI | 4/4 (100%) | Cranelift objects, host executables, bidirectional scalar C ABI, VM/native parity tests | |
| M4 Systems and core library | 4/6 (67%) | Scalar structs, read-only local slices, scoped ownership, bounded and streaming file I/O | General allocator APIs, broader core library |
| M5 Initial self-hosting | 4/4 (100%) | Compile own sources, stage 1 builds stage 2, stage 2 reproduces stage 3, fixture parity | Broader feature parity and native target coverage |
| M6 Optimized native | 8/8 (100%) | LLVM release backend, optimized LLVM SSA inspection, ThinLTO on macOS, backend semantic parity tests, reproducible bootstrap benchmark, block-local SSA passes, explicit generic functions, portable four-lane integer SIMD | Further SSA, generics, and SIMD work is listed below |
| M7 Parallel and incremental | 5/5 (100%) | File-level dependency resolution, persistent bytecode and per-source token caches, invalidation tested against clean builds, deterministic multicore function lowering, measured SIMD lexer comment scanning | |
| M8 GPU compiler research | 4/4 (100%) | Optional WGSL trivia classification, CPU parity on Apple GPU, crossover measurements on one host, opt-in adaptive scheduling with CPU recovery | |
| M9 Ecosystem | 4/5 (80%) | Package workflow, stdio language server diagnostics and formatting, conservative indentation formatter, source libraries for byte buffers, ASCII text, numeric conversion, POSIX paths, recoverable file I/O, integer vectors, hex, UTF-8, CSV, JSON parsing, base64, URI components, binary word codecs, and LEB128 | Debugger |
| M10 Advanced language | 0/5 (0%) | | Async, reflection, native GPU kernels, wider targets, freestanding builds |

The [DOOM-written compiler](compiler/README.md) exposes a CLI and produces
portable bytecode for its bootstrap subset, including local const arrays
and read-only slices. The DOOM-written C11 backend supports scalar C linkage and the bootstrap
runtime, and can translate its own compiler sources for GCC or Clang.
It streams C11 function bodies larger than the individual byte buffer limit.
The [bootstrap script](tools/bootstrap-c11.sh) also accepts a DOOM bytecode
seed running in the VM. The Rust driver executes bytecode in the VM and
supplies Cranelift and LLVM for native builds. Both frontends specialize
explicit generics and check scalar C signatures. The DOOM module loader
resolves locked package aliases using a package plan from the Rust driver.
The [native benchmark](benchmarks/README.md) records the current optimized
backend comparison on one workload.

## Next checkpoints

- Resolve licensing and branding for public distribution and choose a
  minimum Linux distribution baseline. The candidate smoke checks ran on
  macOS ARM64, Debian 13 x86-64, and Debian 12 ARM64. Follow the
  [release checklist](docs/release-checklist.md).

- Measure multicore scaling and extend caching beyond token streams to checked declarations.

- Extend SSA optimization across basic blocks with explicit merge values.
- Extend the explicit generic subset with inference and interface
  constraints once specified.
- Measure SIMD on vector workloads and extend the set of portable vector
  operations as needed.
- Extend the DOOM compiler's lowering coverage and refine semantic
  diagnostics to highlight individual expressions and declarations.
- Specify general allocation, strings, and collections for further
  standard library work.
- Extend limit diagnostics to oversized declarations and individual
  lowering buffers. The C11 self-host test exercises a translation unit
  whose DLI approaches the bootstrap limit.
- Evaluate native C11 bootstrap portability beyond the tested host configurations.
- Move the registry installation workflow behind DOOM-owned interfaces.
- Expand native execution checks and benchmarks across supported hosts.
