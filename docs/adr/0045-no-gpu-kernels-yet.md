# 0045 Leave GPU kernels out of the first release

Replaced by [0055](0055-kernels.md).

## Decision

The language has no `@gpu` functions for now. Programs that need a GPU call
its C interface: imported headers cover Vulkan, CUDA, and WebGPU, and kernels
stay in the language of that interface.

## Reasons

- The specification leaves address spaces, synchronization, bounds checks, and
  the memory model open. Rules that turn out wrong would have to stay.
- Checked arithmetic and indexes are part of the language in every build. A
  kernel cannot stop the program when a check fails, so the same function
  would mean something else on a GPU.
- WGSL has no 64-bit integers, which are common in DOOM code. Another output,
  such as SPIR-V, would need a second backend.
- No program written in DOOM so far needs one. Threads and SIMD vectors cover
  the ones that exist.

## Consequences

The specification stays unchanged, and `STATUS.md` lists the difference. A
first step later would be a separate design for kernels that only allow types
and operations with the same meaning on both sides.
