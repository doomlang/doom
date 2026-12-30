---
title: Safety
description: What DOOM checks before and while a program runs, and what it does not.
path: /safety
order: 7
---

# Safety

## Before the program runs

- A reference never outlives its value
- A value cannot change while someone else looks at it
- A value that was given away cannot be used
- Only values that are safe to share reach another thread
- A `T | null` or `Result` must be handled
- `match` covers every case

## While the program runs

These checks are active in debug and in release builds:

- Indexes and ranges
- Overflow of integers, division by zero, and shifts
- Conversions with `as` that would lose a value
- Slices of text that would cut a character

A failed check prints the place and ends the program with status 101. When
wrapping around is what you want, ask for it: `wrappingAdd`, `checkedAdd`, and
`saturatingAdd`.

## Outside of these rules

Raw pointers, calls to C, and changes of global variables need an `unsafe`
block. The other rules stay active inside.

## What is not guaranteed

- The borrow checker and the `unsafe` code in the standard library are tested,
  also with sanitizers and damaged programs, but nobody independent has
  reviewed them.
- Two calls of a kernel can change the same element at the same time. The
  result is then a wrong number, never damaged memory. `Atomic` avoids it.
- Memory can leak through cycles of shared values. This is safe, but not
  nice.
- Deep recursion ends with a stack overflow.
- The functions in `std/crypto` pass the published test vectors, but have not
  been audited.

DOOM is young. Do not rely on it for security yet.
