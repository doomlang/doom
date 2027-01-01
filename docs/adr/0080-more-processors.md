# 0080 Machine code for every desktop system

Extends [0078](0078-machine-code.md).

## Context

Only Macs with an Apple processor got machine code from us. Everybody else still waited for
a C compiler with every `doom run`, and most servers and CI machines run Linux on x86-64.

## Decision

`doom run`, `doom test`, and `doom eval` write machine code on Linux, macOS, and Windows, for
x86-64 and ARM64. `--backend native` also makes programs without an operating system and
static libraries.

- **One code generator, two assemblers.** `native` decides what to do and asks an interface,
  `Machine` in `compiler/machine.dm`, for the instructions. `arm64` and `x64` implement it.
  The generator uses the register numbers of ARM, and `x64` translates them to the fewer
  registers that it has.
- **Calls still follow the rules of C, which differ for each system.** Linux and macOS on
  x86-64 look at every eight bytes of a struct and pass them in a general or a vector
  register. Windows gives every argument a number and passes everything above eight bytes by
  its address. ARM has three variants. `Assignment` in `compiler/native.dm` knows all five.
  An own convention would have been faster in places, but every function that C can see would
  have needed an adapter.
- **One file format for each system**: `macho`, `elf`, and `coff`, for the linker that is
  installed.
- **An own linker for Linux.** `elflink` adds the runtime and looks up functions in the C
  library, glibc or musl, which it finds by asking the C compiler for its place. Programs ask
  for the same versions of these functions as with any other linker. As on macOS, everything
  unusual goes to the linker of the system, and `--timings` tells why. Linux starts new files
  without a delay, so they need no help from `doom`.
- **No new helpers that need a C library.** The runtime divides and converts numbers with 128
  bits itself, so programs without an operating system can use them.

What a C compiler still does: release builds, `doom build` (until [0081](0081-describe-programs.md)), shared
libraries, other processors, and functions for graphics cards.

## How it is tested

The tests of the language and the standard library run with the new code on Ubuntu, macOS, and
Windows, each with x86-64 and ARM64. `tools/backends.py` compares random programs on all of
them. Calls are the part where a mistake is easy and hard to notice, so there is also
`tools/calls.py`: it writes random structs and functions, calls from DOOM to C and back, and
compares every value that arrives. `tools/bare-metal.sh` starts a program without a system on
two emulated computers.

## Measurements

The compiler itself as the program, with an empty cache, on Linux with an ARM processor (a
virtual machine on an Apple M5):

| | C | Machine code |
|---|---|---|
| translate MIR | 33 ms | 9 ms |
| C compiler | 2148 ms | once for the runtime |
| link with the linker of the system | 71 ms | 27 ms |
| link ourselves | | 8 ms |
| `doom run` after a change of a small program | 37 ms | 5 ms |
| debug build that checks the compiler | 1.6 s | 1.1 s |

## Consequences

Programs for x86-64 keep at most five numbers and pointers in registers, seven on Windows,
and no floats, because calls preserve only those. ARM has ten and eight.

On ARM without an operating system, memory has to be set up as normal memory before DOOM code
runs, as for C code. Otherwise the processor refuses addresses that are not aligned.
