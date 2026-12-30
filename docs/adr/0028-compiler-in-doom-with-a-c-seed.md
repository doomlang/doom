# 0028 Write everything in DOOM and bootstrap from generated C

Supersedes 0001, 0003, 0004, 0008 to 0014, 0017, 0019, and 0027.

## Decision

The compiler, the standard library, and every tool are written in DOOM. The
Rust bootstrap, its bytecode VM, and the Cranelift, LLVM, and WGSL code are
gone. They remain in the Git history before this change.

The compiler has one backend that writes C11 with GNU extensions. Its own
translation is checked in as `bootstrap/doom.c`. `tools/bootstrap.sh` compiles
that file, builds the compiler from source with it, and compares the C of two
generations byte for byte.

## Reasons

Two frontends had to agree on every rule, and the DOOM one lagged behind. One
implementation removes that work. C reaches every platform with a C compiler,
gets the optimizer and debug information of Clang and GCC, and needs no
binaries in the repository.

## Consequences

- The specification lists a VM, Cranelift, and LLVM as backends. They are
  replaced by C, and by an interpreter for compile-time code (0033).
- Building programs needs a C compiler.
- New language features used by the compiler itself take two steps, see
  [CONTRIBUTING.md](../../CONTRIBUTING.md).
- Generated C is compiled with `-fwrapv` and `-fno-strict-aliasing`, and all
  other behavior that C leaves undefined is checked before it happens.
