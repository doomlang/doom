# 0030 Check numbers in every build

Supersedes 0002.

## Decision

- Overflow, division by zero, shifts that are too long, and indexes out of
  bounds stop the program with a location and exit status 101, with and
  without optimization.
- `wrappingAdd`, `wrappingSub`, `wrappingMul`, and `truncate` ask for modular
  arithmetic.
- `as` between integers checks the range. From floating point it truncates
  and checks the range.
- Literals adopt the type that the surrounding code expects, then `i32` or
  `f64`.
- Indexes accept every integer type. A negative index is out of bounds.
- A panic ends the program. It does not unwind, so destructors do not run.
