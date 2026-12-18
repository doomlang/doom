# Bootstrap architecture

Use one dependency-free Rust workspace member with modules at compiler phase
boundaries. Split crates when build isolation or independently usable APIs
justify it. Development uses macOS ARM64. The bootstrap frontend and VM have no
native target dependency. Choose and verify the first native target at M3.

Store UTF-8 once per file with 32-bit file IDs and byte spans. Use contiguous
token and syntax buffers with typed integer indices. Keep the CPU implementation
as the reference for later SIMD, parallel and optional GPU implementations.

The first subset is a single module of functions and block-scoped bindings,
with i32, i64, bool and void. Preserve the existing grammar for future features.
The frontend rejects unsupported constructs with a source diagnostic. Typed
semantic data feeds backend lowering. Ownership and SSA start when their
consumers need them.
