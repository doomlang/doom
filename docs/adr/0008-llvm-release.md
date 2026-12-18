# 0008 Use Clang for the first LLVM release backend

## Context

The verified register program already carries the operations needed by the VM
and Cranelift. M6 needs an LLVM optimization path that works with the pinned
Rust toolchain and preserves checked integer arithmetic, resource ownership,
and the scalar C ABI.

## Decision

Lower the existing program to C11 and invoke Clang. Use `-O3` for LLVM release
builds and `-O0` for explicit LLVM builds without `--release`. Keep Cranelift
as the default for ordinary builds, with explicit backend selection for
comparison. Clang constructs and optimizes LLVM SSA. The driver can emit
this optimized IR and request ThinLTO when the host linker supports it.
[Clang compiler guide](https://clang.llvm.org/docs/CommandGuide/clang.html)

Emit checked operations explicitly. Use Clang overflow builtins for signed
addition, subtraction, and multiplication. Guard division, narrowing, and
indexed access before the generated C operation. Call the bundled C runtime
for owned buffers and command-line operations. Reuse the host's C ABI for
external scalar functions.
[Clang checked arithmetic extensions](https://clang.llvm.org/docs/LanguageExtensions.html)

Validate the register program before either backend lowers it. Stage native
artifacts in the destination directory and publish them without overwriting
an existing path. The default executable is standalone and uses the host
C library when needed.

## Consequences

The bridge has no Rust LLVM bindings and can be ported using the same
verified register representation. Clang is needed when selecting LLVM.
VM-only builds and Cranelift builds can use their existing toolchains.
Native output continues to target the current host.

The C bridge delegates SSA construction and optimization to Clang. A
DOOM-owned SSA pipeline remains an M6 checkpoint. ThinLTO has been exercised
on macOS ARM64. Availability on other hosts depends on the Clang and linker
combination. Runtime-dependent object output still needs a library linkage
contract. The DOOM-written compiler currently emits portable bytecode.
