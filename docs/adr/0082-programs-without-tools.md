# 0082 Programs without a C compiler

Extends [0079](0079-link-and-start.md) and [0080](0080-more-processors.md).

## Context

We linked programs ourselves on Linux and on Macs with an Apple processor. On Windows and on
other Macs, the linker of the system took longer than everything else together. And even where
we needed no C compiler for the program, we needed one for the runtime, which is written in C.
Installing DOOM therefore meant installing Clang as well, which is by far the larger download.

## Decision

**Macs with an Intel processor** use `linker.dm` too. It knows the other relocations, stubs, and
unwind information now. The output only differs where the processor does: pages of 4 KiB, and no
signature, which these Macs do not ask for.

**On Windows, we continue a finished program.** Writing a linker that understands the libraries of
both Visual Studio and MinGW would be a project of its own, and their startup code changes. So
the linker of the system makes one program with the C library and our runtime, called the base.
It has a table with the addresses of everything a DOOM program can call. `pelink.dm` copies the
base, appends the code and data of the program as new sections, and writes the address of `main`
into the table. A base is good for all programs that call the same functions, and it is kept in
the cache. Programs that call C functions of their own get a base that has those.

**Releases contain the runtime ready-made**: two object files on Linux and macOS, and a base on
Windows. `doom @prepare` makes them while a release is packed. Their directory is named after a
hash of the source of the runtime, so a runtime that someone changed is compiled as before. They
are only used for programs without special wishes: for this computer, without C files, libraries,
and flags.

Without a C compiler, nobody tells us where the C library of Linux is. We look in the usual
directories then.

## Alternatives

- **Writing the runtime in DOOM.** It would end the question, and parts of it will move. But the
  runtime calls the C library of every system, whose structures differ, and C headers know them.
- **Shipping a C compiler**, as Zig does. It would make the download many times larger.
- **Leaving the C library out.** Only Linux promises that system calls stay the same.

## What is missing

Optimized programs still go through C, and will for a long time: Clang is very good at it.
Windows has no debug information in such programs, so `doom build` uses C there if it can.

## How it is tested

`tests/tools/build.dm` makes a runtime, hides every other program, and runs, tests, and builds a
program. `tools/package.sh` does the same with the finished archive. All other tests use these
linkers anyway.

## Measurements

A small program after a change, with `doom run` on the machines of GitHub, including the start
of the program. Their times vary by a third from run to run:

| | With the C compiler | Ourselves |
|---|---|---|
| Windows, x86-64, Visual Studio | 200 ms | 58 ms |
| Windows, x86-64, MinGW | 113 ms | 41 ms |
| Windows, ARM64 | 360 ms | 128 ms |
| macOS, x86-64 | 220 ms | 33 ms |

Linking is 1 to 3 ms of that, and was 70 to 220 ms.
