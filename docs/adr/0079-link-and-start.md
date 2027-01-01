# 0079 Link and start debug builds ourselves

Extends [0078](0078-machine-code.md).

## Context

With our own machine code, `doom run` no longer waited for Clang. Two other costs were left.
The linker of the system took 27 ms for a program that prints one line. Then macOS checked
the new file before it ran for the first time, which took 170 to 270 ms. That check happens
once for every file with code, so every change of a program paid for it again.

## Decision

**The compiler links.** `compiler/linker.dm` puts our machine code and the object file of the
runtime together and writes a program with a signature, which processors from Apple demand.
The signature names nobody. It holds a hash of every page, like the one that the linker of
the system writes when nobody signs.

It only knows what our programs contain. Flags from `--link`, frameworks, Objective-C, and C++
go to the linker of the system. So does a program with a missing function, because that linker
has the better error message. `--timings` tells why it was used.

**`doom` starts the program inside a process of its own.** `doom run` and `doom test` start
`doom` again, and that process loads the program into its memory, fills in the addresses, and
calls `main`. This is how JIT compilers work, and macOS has no new file to check. The program
still has its own process, and its file is a normal program that also runs by itself.

- `executablePath()` and the first argument name that file, not `doom`. Programs that start
  themselves again work.
- Variables of threads need help, because the system only prepares them for programs that it
  loaded. The loader brings a short function for that.
- What the loader does not recognize, it starts as a normal program.

## Measurements

On an Apple M5 with a compiler built with `--release`:

| | Before | Now |
|---|---|---|
| link a program with one line | 27 ms | 1 ms |
| link the compiler | 31 ms | 11 ms |
| `doom run` after a change of a small program | 340 ms with C | 12 ms |

## Consequences

Tools such as `ps` show `doom @start` and the file for a program from `doom run`. To look at a
program in a debugger, build it with `doom build`, which was already the way to get names and
lines.

The runtime still comes from a C compiler, once after each update of DOOM.
