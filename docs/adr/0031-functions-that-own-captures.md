# 0031 Separate functions that borrow from functions that own

## Decision

`(A) => B` is a pair of pointers to code and to borrowed captures. It never
allocates and cannot outlive what it uses. `move (A) => B` owns its captures
in one heap allocation, moves like other owners, and can be returned and
stored. The `move` before a closure makes the allocation visible.

`& ThreadSafe` after a function type also requires captures that other
threads can use. `ThreadSafe` is derived from the parts of a type. Types with
raw pointers assert it with `unsafe extend`.
