---
title: Performance
description: Benchmarks against C, Rust, and Go, start time, size, and the speed of the compiler.
path: /performance
order: 5
---

# Performance

All numbers come from an Apple M5 with macOS 27, in December 2026. The
compilers were Apple Clang 21 with `-O2`, Rust 1.98 with `-O`, and Go 1.27.

## Running programs

Processor time in seconds, the median of 5 runs. Less is better.

| Program | | DOOM | C | Rust | Go |
|---|---|---:|---:|---:|---:|
| `fib` | recursive calls | 0.61 | 0.37 | 0.37 | 0.56 |
| `nbody` | floating point numbers | 0.09 | 0.13 | 0.09 | 0.14 |
| `sieve` | array accesses | 0.15 | 0.15 | 0.15 | 0.14 |
| `trees` | many small allocations | 0.26 | 0.55 | 0.56 | 1.01 |
| `words` | text and hash maps | 0.15 | | 0.13 | 0.16 |
| `lines` | writing and splitting text | 0.23 | | 0.25 | 0.39 |
| `maps` | a hash map with a million entries | 0.34 | | 0.25 | 0.40 |
| `numbers` | sorting 10 million numbers | 0.05 | | 0.11 | 0.63 |
| `pairs` | sorting 5 million pairs in stable order | 0.11 | | 0.09 | 1.00 |
| `json` | reading and writing JSON | 0.60 | | | 2.38 |

**Where DOOM is slower.** DOOM stops a program when an integer overflows, also
in release builds. `fib` consists of almost nothing but additions and calls,
so the checks show the most there. Rust takes 0.64 seconds with the same
checks.

A map with a million entries is slower than in Rust, because DOOM remembers the
order of the entries.

**Where DOOM is faster.** Long lists of numbers are sorted by their digits
instead of by comparing. Its own allocator is good at many small values, which
decides `trees`. C and Rust can use such an allocator too. The lead over C in
`nbody` comes from optimizing the program as a whole, which C does with an
option.

## Graphics cards

Milliseconds for one `dispatch` of a kernel on the same machine, with its ten
processor cores alone and with its graphics card:

| Work | Cores | With the card |
|---|---:|---:|
| Mandelbrot set, 4 million points | 185 | 13 |
| Gravity between 30,000 bodies | 118 | 24 |
| Adding 20 million numbers to others | 3 | 3 |
| The same for 2,000 numbers | 0.001 | 0.001 |

The last two stay on the cores, because the card would not be faster. The
first dispatch of a kernel is slower, since the graphics driver has to build
a program, which takes about 80 milliseconds.

## Starting and size

A program that prints one line:

| | DOOM | C | Rust | Go |
|---|---:|---:|---:|---:|
| Start to end | 2.0 ms | 2.0 ms | 2.2 ms | 2.4 ms |
| Size | 54 KB | 33 KB | 469 KB | 2,413 KB |

There is no virtual machine and no garbage collector to start, and a program
only contains the parts of the library it uses.

## The compiler

| | |
|---|---:|
| Check a small program | 4 ms |
| Check the compiler, 21,600 lines and the library | 79 ms |
| Check a generated project of 252,000 lines | 198 ms |
| Run a program that did not change | 5 ms |
| Build a small new program | 65 ms |
| Build the compiler for debugging, nothing cached | 1.4 s |
| Build the compiler for release, nothing cached | 3.7 s |

The very first build on a machine also compiles the runtime, which adds a
tenth of a second. macOS also inspects every new program before its first
start, which takes about 0.17 seconds for programs of any language. `doom eval`
avoids that when a piece of code needs nothing from the system.

Reading and splitting files, writing C, and the C compiler use all processor
cores. Checking types uses one. We also tried a GPU: opening it takes longer
than the work it could take over, as the
[measurements](../docs/adr/0043-threads-instead-of-a-gpu.md) show.

## Measure it yourself

```sh
sh benchmarks/run.sh
```

The [programs](../benchmarks) are short enough to read. They are small and ran
on one machine, so they say little about large applications. `std/bench` and
`doom bench` measure your own functions.
