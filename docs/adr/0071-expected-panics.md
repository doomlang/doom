# 0071 Tests that expect a panic

## Context

A panic ends the program, so a test could not check that `list[9]` panics. Programs for that
had to start themselves as another process.

## Decision

- `test "name" panics "text" { }` passes when the program panics with a message that contains
  the text. The text is optional.
- The program still ends with the panic. `doom test` already starts the program again after a
  failed test, and now also after an expected panic, which costs a few milliseconds.

A function like `assertPanics(() => ...)` would have to go on after the panic. Locks would
stay locked and values would never be destroyed, so later tests could fail for no reason.

## Consequences

- One test checks one panic.
- It works for panics in other threads and in async code, and when the compiler runs the
  tests itself.
