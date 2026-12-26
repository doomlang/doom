# DOOM roadmap

**43 of 54 tracked checkpoints complete (80%). M6 is 8 of 8 complete (100%) within the initial scope.**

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
| M4 Systems and core library | 4/6 (67%) | Scalar structs, read-only local slices, scoped ownership, byte file I/O | General allocator APIs, broader core library |
| M5 Initial self-hosting | 4/4 (100%) | Compile own sources, stage 1 builds stage 2, stage 2 reproduces stage 3, fixture parity | Further feature parity and native emission are ongoing compiler-port work |
| M6 Optimized native | 8/8 (100%) | LLVM release backend, optimized LLVM SSA inspection, ThinLTO on macOS, backend semantic parity tests, reproducible bootstrap benchmark, block-local SSA passes, explicit generic functions, portable four-lane integer SIMD | Further SSA, generics, and SIMD work is listed below |
| M7 Parallel and incremental | 5/5 (100%) | File-level dependency resolution, persistent bytecode and per-source token caches, invalidation tested against clean builds, deterministic multicore function lowering, measured SIMD lexer comment scanning | |
| M8 GPU compiler research | 4/4 (100%) | Optional WGSL trivia classification, CPU parity on Apple GPU, crossover measurements on one host, opt-in adaptive scheduling with CPU recovery | |
| M9 Ecosystem | 1/5 (20%) | Local packages, locked SemVer resolution, portable and native builds, filesystem registry and publishing | Language server, formatter, debugger, wider libraries |
| M10 Advanced language | 0/5 (0%) | | Async, reflection, native GPU kernels, wider targets, freestanding builds |

The [DOOM-written compiler](compiler/README.md) exposes a CLI and produces
portable bytecode for its bootstrap subset. It still uses the Rust VM to
execute that bytecode. The Rust compiler handles native code generation,
scalar C interoperability, arrays, and slices. The
[native benchmark](benchmarks/README.md) records the current optimized
backend comparison on one workload.

## Next checkpoints

- Measure multicore scaling and extend caching beyond token streams to checked declarations.

- Extend SSA optimization across basic blocks with explicit merge values.
- Port generic specialization to the DOOM compiler. Extend the initial
  generic subset with inference and interface constraints once specified.
- Measure SIMD on vector workloads and extend the set of portable vector
  operations as needed.
- Extend the DOOM compiler's lowering coverage and add source-located
  semantic diagnostics.
- Expand native execution checks and benchmarks across supported hosts.
