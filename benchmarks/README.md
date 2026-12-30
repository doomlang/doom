# Benchmarks

`sh benchmarks/run.sh` runs the same programs in DOOM, C, Rust, and Go, and
checks that all print the same output. Compilers that are not installed are
left out. The table has the median of 5 runs, in seconds of processor time, on
an Apple M5 with macOS 27 in December 2026. The compilers were Apple Clang 21
with `-O2`, Rust 1.98 with `-O`, and Go 1.27.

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

What is behind the numbers:

- DOOM checks integers for overflow in release builds, and the others do not.
  `fib` consists of almost nothing but additions and calls. Rust with
  `-C overflow-checks=on` takes 0.64 seconds.
- DOOM optimizes programs as a whole. C with `-flto=thin` takes 0.09 seconds
  for `nbody` as well.
- DOOM brings its own allocator, which decides `trees`. C and Rust use the one
  of macOS here, and would gain from another one.
- The last six have no C version, because C has no hash map, no text that
  grows, and no JSON. Rust has no JSON in its library.
- DOOM keeps the order of entries in maps, which costs a second look into
  memory for each access in `maps`.
- DOOM sorts long lists of integers by their digits. The other two compare.
- Trees of any JSON are slow in Go, which prefers to read into structs.

These are small programs on one machine. They say little about large ones.
