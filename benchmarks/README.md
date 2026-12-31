# Benchmarks

The same small programs in DOOM, C, Rust, and Go. Run them on your machine with

```sh
sh benchmarks/run.sh
```

The script checks that all versions print the same output, and leaves out
languages that are not installed.

The numbers below are from an Apple M5 with macOS 27 in December 2026. We used
Apple Clang 21 with `-O2`, Rust 1.98 with `-O`, and Go 1.27.

## Running programs

Processor time in seconds, the median of 5 runs. Less is better.

| Program | What it does | DOOM | C | Rust | Go |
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

Some cells are empty because the standard library of that language lacks what
the program needs. C has no hash map and no text that grows, and Rust has no
JSON.

### Why the numbers differ

- **`fib`** is almost nothing but additions and calls, and DOOM checks every
  addition for overflow. Rust takes 0.64 seconds with `-C overflow-checks=on`.
- **`nbody`** gains from optimizing the whole program at once. C takes 0.09
  seconds as well with `-flto=thin`.
- **`trees`** measures the allocator. DOOM brings its own, while C and Rust use
  the one of macOS here. A faster allocator would help them too.
- **`maps`** is slower than in Rust because maps in DOOM remember the order of
  their entries, which costs a second memory access.
- **`numbers`** is fast because DOOM sorts long lists of integers by their
  digits. Rust and Go compare them.
- **`json`** reads documents of any shape, which is slow in Go. Reading into
  structs is what Go is made for.

These programs are small and ran on one machine. They tell you little about a
large application.

## Kernels

Milliseconds for one `dispatch`, with ten processor cores alone and with the
graphics card of the same machine:

| Work | Cores | With the card |
|---|---:|---:|
| Mandelbrot set, 4 million points | 185 | 13 |
| Gravity between 30,000 bodies | 118 | 24 |
| Adding 20 million numbers to others | 3 | 3 |
| Adding 2,000 numbers to others | 0.001 | 0.001 |

DOOM ran the last two on the cores, because the card would not have been
faster. The first dispatch of a kernel takes about 80 milliseconds longer while
the graphics driver prepares it.

## Start time and size

A program that prints one line:

| | DOOM | C | Rust | Go |
|---|---:|---:|---:|---:|
| Start to end | 2.0 ms | 2.0 ms | 2.2 ms | 2.4 ms |
| Size | 54 KB | 33 KB | 469 KB | 2,413 KB |

## The compiler

| | |
|---|---:|
| Check a small program | 4 ms |
| Check the compiler itself, 21,600 lines and the library | 79 ms |
| Check a generated project of 252,000 lines | 198 ms |
| Run a program that did not change | 5 ms |
| Build a small new program | 65 ms |
| Build the compiler for debugging, nothing cached | 1.4 s |
| Build the compiler for release, nothing cached | 3.7 s |

macOS inspects every new program before its first start. That adds about 0.17
seconds in any language and is not part of these numbers.

## Measuring your own code

`std/bench` measures functions, and `doom bench` runs the programs in the
`bench` directory of your package. See
[tests and benchmarks](../docs/commands.md#tests-and-benchmarks).
