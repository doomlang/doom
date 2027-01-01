# 0074 Check generic code that nothing calls

## Context

Generic code is compiled for each type it is used with, and only then are its bounds,
fields, and operators known. A generic function that nothing called was parsed and
nothing more. Whoever wrote a library saw a misspelled name only after the first call,
and maybe in the program of somebody else.

Languages with strict bounds check such a function once and for all. DOOM allows a body to
use what the type happens to have, like templates, so it cannot do that without breaking
programs.

## Decision

After everything else, the compiler looks at the generic functions and methods of the
program that have no calls. An empty struct with a mark in its name stands for every type
parameter. It implements every interface. A message that mentions the mark says something
about a type parameter and is dropped, and everything else is wrong for all types.

Only functions of the program itself are checked, not those of its packages. Nothing of
this reaches the generated program.

## Consequences

- Unknown names, missing fields of known types, and wrong types of results are found
  without a call. For the compiler itself, this takes about one millisecond.
- A mistake in the use of a type parameter still needs a call, and so does a mistake with
  ownership, because the functions that such code calls are not compiled.
