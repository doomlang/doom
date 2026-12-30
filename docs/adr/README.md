# Design decisions

Records up to 0027 describe the Rust bootstrap and the first DOOM compiler,
which 0028 replaced. They are kept as history.

## Current

- [0028 Write everything in DOOM and bootstrap from generated C](0028-compiler-in-doom-with-a-c-seed.md)
- [0029 Infer lifetimes and check borrows on instructions](0029-ownership-with-inferred-lifetimes.md)
- [0030 Check numbers in every build](0030-numbers-and-indexes.md)
- [0031 Separate functions that borrow from functions that own](0031-functions-that-own-captures.md)
- [0032 Resolve packages inside the compiler](0032-packages-in-doom.md)
- [0033 Interpret checked instructions at compile time](0033-compile-time-code.md)
- [0034 Turn async functions into state machines](0034-async-functions.md)
- [0035 Import headers with Clang](0035-c-interoperability.md)
- [0036 Build without an operating system](0036-freestanding-programs.md)
- [0037 Combine static and dynamic interfaces](0037-iterators-and-dynamic-interfaces.md)
- [0038 Build vectors into the type system](0038-simd-vectors.md)
- [0039 Split debug builds and cache objects](0039-parallel-builds-and-debugging.md)
- [0040 Reuse finished programs and keep C units stable](0040-reuse-of-finished-work.md)
- [0041 Run pieces of code inside the compiler and serve agents](0041-tools-for-agents.md)
- [0042 A registry server in DOOM](0042-registry-server.md)
- [0043 Compile with threads instead of a GPU](0043-threads-instead-of-a-gpu.md)
- [0044 Release builds of several files](0044-release-builds-of-several-files.md)

## History

- [0001 Bootstrap architecture](0001-bootstrap.md)
- [0002 Provisional bootstrap integer rules](0002-bootstrap-integers.md)
- [0003 Register bytecode for the bootstrap](0003-register-bytecode.md)
- [0004 Host native backend](0004-native-host.md)
- [0005 Local file modules](0005-local-modules.md)
- [0006 Bootstrap values and ownership](0006-bootstrap-ownership.md)
- [0007 Bootstrap byte buffers and runtime paths](0007-bootstrap-buffers.md)
- [0008 Use Clang for the first LLVM release backend](0008-llvm-release.md)
- [0009 Optimize verified register code with block-local SSA](0009-block-local-ssa.md)
- [0010 Define the first generic and SIMD subsets](0010-generics-and-simd.md)
- [0011 Cache bytecode from resolved project snapshots](0011-portable-bytecode-cache.md)
- [0012 Lower checked functions on scoped workers](0012-parallel-function-lowering.md)
- [0013 Dispatch long comment searches to SIMD](0013-simd-comment-scanning.md)
- [0014 Classify lexical trivia with optional GPU compute](0014-gpu-trivia-classification.md)
- [0015 Resolve local packages from locked manifests](0015-local-packages.md)
- [0016 Reuse the bootstrap frontend for editor tools](0016-editor-tools.md)
- [0017 Compile source standard modules and reuse native lowering](0017-stdlib-and-native-bootstrap.md)
- [0018 Return statuses from bounded file operations](0018-recoverable-file-operations.md)
- [0019 Carry C linkage in native link IR](0019-native-link-ir.md)
- [0020 Share validated package plans with the DOOM compiler](0020-locked-package-plans.md)
- [0021 Validate package metadata in the DOOM compiler](0021-doom-package-validation.md)
- [0022 Generate package locks and verify registry releases in DOOM](0022-doom-lock-generation.md)
- [0023 Stream release checksums and generate locked package plans in DOOM](0023-streaming-checksums-and-package-plans.md)
- [0024 Expand DOOM package metadata and group package commands](0024-expanded-package-metadata-and-cli.md)
- [0025 Use the DOOM frontend for native package builds and publication](0025-doom-native-packages-and-publication.md)
- [0026 Add recoverable file streams with lexical ownership](0026-recoverable-file-streams.md)
- [0027 Emit a C11 translation unit from the DOOM compiler](0027-doom-c11-backend.md)
