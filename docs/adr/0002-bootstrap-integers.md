# Provisional bootstrap integer rules

The bootstrap implements signed decimal i32 and i64 literals. An explicit type
context supplies a literal's width. Within an arithmetic or comparison
expression, a typed operand can also provide context to a literal operand.
Otherwise an integer literal defaults to i32. A directly negated decimal
literal can represent the signed minimum. Other integer expressions preserve
their types, and mixed-width operands require explicit conversion.

Postfix calls bind tighter than prefix minus and logical negation. Prefix
operators bind tighter than as, which binds tighter than multiplication and
division. Binary expressions and chained casts associate left to right.
Assignment associates right to left. Evaluation is left to right, with
short-circuit evaluation of logical AND and OR.

The provisional signed integer conversion preserves the value when it fits
and traps on narrowing overflow. Signed arithmetic is checked in all builds,
including signed minimum divided by minus one. Division truncates toward zero.
Division or remainder by zero traps. These rules apply to the bootstrap subset
pending ratification of the complete numeric and memory model.

A cast supplies no literal context to its operand. For a wide literal, use a
typed binding, return, or argument to establish i64 before converting it. Signed
minimum remainder by minus one traps under the bootstrap checked-division rule.
Parameters are read-only bindings. The outer function block shares the
parameter scope, and nested blocks can shadow names.
