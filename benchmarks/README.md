# Benchmarks

`sh benchmarks/run.sh` compares DOOM programs with equivalent C programs. Both
use the same C compiler with `-O2` and must print the same output. The table
has the median user time in seconds of 9 runs on an Apple M5 with Apple Clang
21, in December 2026.

| Program | | DOOM | C |
|---|---|---:|---:|
| `fib` | recursive calls | 0.62 | 0.37 |
| `nbody` | floating point numbers | 0.14 | 0.13 |
| `sieve` | array accesses | 0.16 | 0.15 |

DOOM checks every index and every integer operation for overflow, and the C
programs check nothing. `fib` consists of almost nothing but additions,
subtractions, and calls, so the checks show the most there.

These are small programs on one machine. They say little about large ones.
