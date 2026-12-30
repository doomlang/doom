# 0036 Build without an operating system

## Decision

`--freestanding` replaces the runtime with a small one that calls
`doom_panic`, and `doom_rt_allocate`, `doom_rt_reallocate`, and
`doom_rt_release` from the program. Everything in `std/core`, `String`,
`Vector`, and the other pure modules works. Modules for files, threads, and
the network fail to link.

[examples/bare-metal](../../examples/bare-metal/README.md) boots on an
emulated RISC-V machine.
