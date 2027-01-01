# 0078 Write machine code for debug builds

Extends [0028](0028-compiler-in-doom-with-a-c-seed.md).

## Context

Since 0028, the compiler writes C and leaves the rest to Clang or GCC. That gives good
optimization on every platform, but it dominates the time of a build. For the compiler
itself, a debug build without a cache took 1.8 seconds in Clang and 0.13 seconds in all
phases of our own. The cache for C files helps after small edits. It does not help after a
change of a central struct, in a fresh checkout, or in CI.

Somebody who runs a program or its tests wants to see the result, and hardly ever needs an
optimizer.

## Decision

The compiler translates its intermediate form, MIR, directly to machine code. The first
target is macOS on ARM. `doom run`, `doom test`, and `doom eval` use it by default.

- **C stays.** Release builds, other systems, and the bootstrap use it. What the new code
  cannot translate, such as functions for graphics cards, makes the whole program go
  through C. `--timings` tells why.
- **Calls follow the rules of C.** Functions of both kinds, the runtime, and libraries call
  each other without adapters. Layouts are those of the interpreter for compile-time code,
  which already matched C.
- **No second intermediate form.** One pass over MIR writes the instructions. Each local
  lives in memory or in one register for the whole function. Numbers and pointers that loops
  use most get the ten registers that calls preserve, and eight for floats.
- **One section for all code.** Functions call each other, and refer to their texts, by
  distances that the compiler knows. Only the runtime and variables are left for the linker.
- **The same checks.** Overflow, bounds, and casts stop a program with the same message at
  the same place.

`doom build` keeps using C without `--release`, because Clang describes programs to
debuggers and the new code does not yet.

## Measurements

The compiler itself, about 30000 lines, on an Apple M5, with a compiler built with
`--release` and an empty cache:

| | C | Machine code |
|---|---|---|
| translate MIR | 25 ms | 7 ms |
| C compiler | 1821 ms | 244 ms, once for the runtime |
| link | 41 ms | 31 ms |
| debug build that checks the compiler | 1.43 s | 1.00 s |

The last line is the speed of the result. It is faster than C without optimization, and
much slower than a release build.

## How it is tested

`tools/backends.py` writes random programs with every type of number, structs that C passes
in different ways, loops, and enums. It translates each of them both ways and compares what
they print and where they stop. The tests of the language and the standard library run with
both as well.

## Next steps

1. Describe lines and variables to debuggers, and use the machine code for `doom build`, which
   [0081](0081-describe-programs.md) does on most systems.
2. Linux on ARM and x86-64, then Windows.
3. Link without the linker of the system, which [0079](0079-link-and-start.md) does, with a
   runtime that comes ready with DOOM. Then debug builds need no C compiler at all.
4. Optimize, which is the long part. C remains for release builds until measurements say
   otherwise.
