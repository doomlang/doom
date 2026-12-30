# 0037 Combine static and dynamic interfaces

## Decision

Interfaces are nominal and can have default methods. Generic code is compiled
for each type. `&dyn Shape` is a pointer to a value and to a table of methods,
and `Owned<dyn Shape>` owns it. Only methods without type parameters that take
`self` by reference are reachable through `dyn`.

`Iterator<T>` needs only `next`. Its other methods are defaults that return
lazy adapters without allocating. `for` accepts slices, iterators, and types
with an `iterate` method. A range is an iterator, and `for` over a literal
range is a plain counting loop.
