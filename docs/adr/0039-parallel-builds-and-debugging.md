# 0039 Split debug builds and cache objects

Replaces 0011 and 0012. [0044](0044-release-builds-of-several-files.md) changed release
builds.

## Decision

Checking a program takes a fraction of a build and runs again every time.
Compiling the C dominates, so debug builds spread functions over up to 16 C
files by a stable hash of their names. The files compile in parallel, and
objects are cached under a hash of their text, the flags, and the compiler in
`DOOM_CACHE` or `~/.cache/doom`. Objects unused for 30 days are removed.

Release builds stay one file, because the optimizer works best on a whole
program.

Debug builds name types, fields, and variables after the source and use
`#line`, so gdb and lldb show DOOM code. Column numbers are left out, because
they would refer to the generated C.

## Measurements

Building the compiler, about 14000 lines, on an Apple silicon Mac: 0.85 s
without a cache, 0.60 s after a change to one function, and 0.38 s without
changes. One file without a cache took 2.1 s.
