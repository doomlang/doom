# 0040 Reuse finished programs and keep C units stable

Extends 0039.

## Decision

A finished program is stored with the paths and content hashes of every file
it came from, the options, and the compiler. A build whose files did not
change only compares hashes. Programs with warnings are not reused, because
the warnings have to appear again.

Names in the generated C depend on declarations instead of the order of
discovery, and each unit contains only the declarations that it uses. A small
change therefore leaves most units byte for byte the same, and their objects
come from the cache.

Hashes of cached files use a fast 128-bit function without protection against
deliberate collisions, since the cache belongs to the user. Checksums of
packages use SHA-256.

The runtime has its own allocator with lists of free blocks per thread and
size, which makes the compiler and most programs faster than the allocator of
macOS does. `-DDOOM_SYSTEM_MALLOC` and sanitizers select the system allocator.

## Measurements

Debug builds of the compiler, about 18000 lines, on an Apple M5, medians:

| Change | Before | After |
|---|---|---|
| nothing | 509 ms | 4 ms |
| text in one function | 315 ms | 189 ms |
| a new function | 774 ms | 195 ms |
| a new field in a central struct | 781 ms | 521 ms |
| no cache | 771 ms | 896 ms |

Checking the compiler takes 98 ms instead of 398 ms. The borrow checker visits
callees first and keeps state between functions.
