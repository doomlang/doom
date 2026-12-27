# 0017 Compile source standard modules and reuse native lowering

The Rust bootstrap bundles DOOM source modules under canonical `std/...`
names. They go through the normal parser and resolver, including
transitive source imports. Incremental bytecode cache keys include their
source bytes. Built-in standard modules retain their existing intrinsic
interfaces.

The DOOM-written compiler locates registered source standard modules in
the directory passed to `--std-dir`. It loads them through the same module
loader it uses for relative imports. The older `--std-ascii FILE` flag
continues to locate other source modules alongside the named file.

Both backends can build a native host executable from verified `.dvm`.
This lets a DOOM-to-DOOM bootstrap regenerate a native compiler through a
shared bytecode interface. Native lowering, runtime linkage, bytecode
verification, and VM execution still come from the Rust bootstrap toolchain.
An executable build requires a valid entry point and uses the existing
native backend selection and optimization profile.
