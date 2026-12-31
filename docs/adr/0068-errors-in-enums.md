# 0068 Let `?` choose the variant of an error

## Context

Since [0049](0049-errors-as-text.md), `?` turns errors into text. A program that reacts to
its errors has an enum such as `LoadError` with a variant for files and one for JSON. There,
every `?` needed `.mapErr((error) => LoadError.Io(error))`.

## Decision

- If the function returns an enum and exactly one variant holds the type of the error and
  nothing else, `?` puts the error into that variant.
- If two variants hold it, the compiler names both and asks for `mapErr`.
- Only structs and enums are put into a variant. A `String` or a number does not say what
  went wrong, so `Missing(name: String)` never takes a text error by accident.
- It is one step. An error is not put into an enum inside of another enum.

Rust uses `From` for this, which needs an implementation for each variant or a macro. An
interface would also allow conversions that run code, and a `?` would no longer show that.

## Consequences

- A new variant with the same type as an old one makes such a `?` an error, not a silent
  change of its meaning.
- Errors that carry more, such as the path of the file, still need `mapErr`.
