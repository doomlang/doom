# 0038 Build vectors into the type system

Supersedes the SIMD part of 0010.

## Decision

`simd<T, N>` has 2 to 64 lanes, a power of two, of integers up to 64 bits or
floating point numbers. Operators work on lanes. Lanes of integers wrap, since
checking each lane would defeat the purpose. There is no integer division,
because processors lack it.

The backend uses the vector extension of GNU C, which splits vectors that the
target cannot hold. Results are the same on every target. Comparisons return
a `Mask`. Loading from a slice checks its length.
