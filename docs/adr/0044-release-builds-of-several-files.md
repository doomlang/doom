# 0044 Release builds of several files

Changes 0039, which kept release builds in one C file.

## Decision

Release builds of programs and shared libraries are split like debug builds.
Clang optimizes across the files with ThinLTO, and its linker keeps finished
parts in the cache. The runtime takes part, so its functions can be inlined.

The compiler tries once per C compiler whether a program of two files builds
and runs that way, with the default linker and then with `lld`. When neither
works, and for other targets, static libraries, and freestanding programs, a
release build still is one large file. Flags such as `-flto=full` or
`-fsanitize=address` in `--cflag` also select that way.

## Measurements

The compiler itself on an Apple M5 with Apple Clang 21:

| | one file | several files |
| --- | --- | --- |
| clean release build | 8.2 s | 2.3 s |
| compile and link after a small edit | 8.1 s | 0.11 s |
| `doom check compiler/main.dm` with the result | 63 ms | 62 ms |

`benchmarks/nbody.dm` went from 0.14 to 0.09 seconds, and the other
benchmarks did not change. A clean release build of a small program takes 40
milliseconds longer.
