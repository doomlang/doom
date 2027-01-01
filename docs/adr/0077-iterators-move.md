# 0077 Iterators are not copied in silence

## Context

Types made only of numbers and references are copied when they are assigned or passed. The
iterator over the lines of a text is such a type, so `lines.takeWhile(...)` worked on a copy.
A parser that read a block this way found the same lines again in its next step. Nothing
warned about it, and there was no way to take only some items, because `(&mut lines).take(2)`
made a copy as well.

## Decision

- An iterator that somebody can advance moves like a value that owns memory. That is the
  case in a variable declared with `let` and behind a mutable reference. Using it again is
  an error that explains `&mut` and `clone()`.
- A `const` iterator still copies. Nobody can advance it, so each copy has all items.
- Ranges stay plain values. `self.rows` can be a field that many methods loop over.
- `&mut I` is an iterator if `I` is one. `(&mut lines).take(2)` takes two items out of
  `lines`, and functions for any iterator accept `&mut lines`.
- A method that only borrows its value is looked up in the value behind a reference first,
  so `lines.next()` stays the same function when `lines` is a parameter of type `&mut Lines`.

The borrow checker had to learn a difference for this. It knew for each parameter what the
reference itself refers to and what stands behind it. Now it also knows what stands behind
references inside of the value, so that an item out of `Taken<&mut Lines>` does not seem to
borrow the variable `lines`.

## Consequences

- Programs that used a copied iterator twice on purpose have to write `clone()`.
- `&mut dyn Iterator<T>` has `map`, `filter`, and all other methods of iterators.
