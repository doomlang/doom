# 0049 Let `?` turn errors into text

## Decision

When a function returns `Result<T, String>`, `?` accepts every error that
implements `Display` and returns its text. All other error types must fit
exactly, as before.

## Reasons

- Small programs mix errors of files, JSON, and their own. Writing `mapErr`
  for each of them hides what the program does.
- A `String` cannot be mistaken for a more precise error, so nothing gets lost
  that the caller asked for.
- A general conversion between errors needs an interface that every library
  has to implement. It can still be added.

## Consequences

The conversion allocates, but only when there is an error. Before, such a
call did not compile, so no program changes its meaning.
