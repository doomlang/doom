# Benchmarks

`sh benchmarks/run.sh` runs the same programs in DOOM, C, Rust, and Go, and
checks that all print the same output. Compilers that are not installed are
left out. The table has the median of 7 runs, in seconds of processor time, on
an Apple M5 with macOS 27 in December 2026. The compilers were Apple Clang 21
with `-O2`, Rust 1.98 with `-O`, and Go 1.27.

| Program | | DOOM | C | Rust | Go |
|---|---|---:|---:|---:|---:|
| `fib` | recursive calls | 0.62 | 0.37 | 0.37 | 0.56 |
| `nbody` | floating point numbers | 0.09 | 0.13 | 0.09 | 0.14 |
| `sieve` | array accesses | 0.15 | 0.15 | 0.15 | 0.14 |
| `trees` | many small allocations | 0.26 | 0.55 | 0.55 | 1.01 |
| `words` | text and hash maps | 0.16 | | 0.13 | 0.16 |

What is behind the numbers:

- DOOM checks integers for overflow in release builds, and the others do not.
  `fib` consists of almost nothing but additions and calls. Rust with
  `-C overflow-checks=on` takes 0.64 seconds.
- DOOM optimizes programs as a whole. C with `-flto=thin` takes 0.09 seconds
  for `nbody` as well.
- DOOM brings its own allocator, which decides `trees`. C and Rust use the one
  of macOS here, and would gain from another one.
- `words` has no C version, because C has no hash map. The maps of Rust use a
  slower hash by default that resists attacks.

These are small programs on one machine. They say little about large ones.
