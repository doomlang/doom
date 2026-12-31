# 0064 Taking arrays apart

## Context

`const (a, b) = pair;` and `const { x, y } = point;` work, but the elements of an array
could only be named with `is` or `match`, and only as references. A `[String; 2]` could not
give up its texts at all.

## Decision

- `const [a, b] = array;` and `const [first, .., last] = array;` work for arrays. The length
  is checked while compiling. Slices and vectors get an error that points to `is`.
- The names are values if the array is one, as for tuples and structs, and references if it
  is a reference. In `match`, they stay references, because the length can be unknown there.
- `..rest` is not possible here. The rest of a value would be another array, and the rest of
  a reference a slice, which is more to explain than it helps.
- An array whose elements cannot be copied becomes a tuple with the same layout first. Then
  the rules for moving parts out of tuples apply, and elements without a name are destroyed
  with the tuple.

## Consequences

- `const [a, b] = &mut array;` gives two references that change different elements.
