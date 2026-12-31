# 0065 Holders lend their value

## Context

`Box`, `Rc`, `Arc`, `Owned`, and the guard of a `Mutex` needed `get()` or `getMut()` for
every field, method, and argument. In programs with trees or lists of different widgets, most
errors were about a missing `get()`, and it said nothing that the reader did not know.

## Decision

- An interface `Holder<T>` with `get` marks these types. The compiler calls `get` when the
  holder has no member of that name, for `*`, for an index, and where a `&T` is expected.
- For changes it calls `getMut` if that returns `&mut T`. It is not part of the interface,
  because `Rc` and `Arc` can only lend for reading. `Rc.getMut` keeps its optional result.
- Members of the holder come first, so a new method on a value never changes what a call on
  the holder means. A new method on a holder can. That is why holders have few of them.
- `clone` is not looked up in the value. Someone who writes `rc.clone()` wants another
  owner, and gets the hint to use `share`.
- Only types that say so are holders. A `get` alone means nothing, since maps and cells have
  one too.

## Consequences

- `counter.lock().total += 1` works, and so does passing `&box` to a function.
- Two fields of a value in a `Box` cannot be borrowed for changes at the same time by way of
  the box, because each access borrows the whole box. `const value = box.getMut();` allows it.
- `Rc<Cell<i32>>` still needs `counter.get().get()`, because `Rc` has a `get` of its own.
