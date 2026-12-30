# Contributing

## Layout

| Path | |
|---|---|
| `compiler/` | the compiler and the `doom` command, written in DOOM |
| `std/` | the standard library. `std/core` works without an operating system |
| `runtime/` | the C code that the standard library calls |
| `bootstrap/` | the compiler as one generated C file |
| `tests/language`, `tests/std` | programs that must run |
| `tests/errors` | programs with errors, marked by `//! message` |
| `tests/tools` | tests of the `doom` command |
| `docs/adr/` | why things are the way they are |

Source files go through these steps: `lexer`, `parser`, and `ast` read them,
`compiler` and `typing` resolve names and types, `lower`, `expr`, `statement`,
`pattern`, `call`, and `async` check functions and turn them into the
instructions of `mir`, `ownership` checks moves and borrows and inserts
destruction, `comptime` runs those instructions, and `cgen` writes C.

## Working on the compiler

```sh
sh tools/bootstrap.sh                                   # creates build/doom
build/doom build compiler/main.dm -o build/doom2        # your changes
DOOM_TEST_BINARY=build/doom2 build/doom2 test tests
build/doom2 fmt compiler std tests/std tests/language
build/doom2 doc std -o docs/std.md                      # after changes to std
```

`doom test` takes files too, such as `build/doom2 test tests/std/http.dm`.

`python3 tools/fuzz.py` spends a minute on looking for crashes with damaged
programs.

The compiler and the standard library can only use features that
`bootstrap/doom.c` understands. A new language feature therefore takes two
steps: implement it, update the seed, and use it afterwards.

```sh
cp build/doom2 build/doom
sh tools/update-seed.sh
sh tools/bootstrap.sh
```

Commit an updated seed on its own.

## Changes

- Every feature has a test for programs that work and one for programs that
  must be rejected.
- Unsupported code gets an error with a location, never a silent difference.
- Decisions that affect the language or its architecture get a record in
  `docs/adr`. The [specification](DOOM_LANGUAGE_SPEC.md) does not change
  without the approval of the maintainer.
- Commits are small and have one line in the form `feat: describe the change`.

## Releases

1. Run the tests on every platform in [STATUS.md](STATUS.md) and update it.
2. Set the version in `compiler/main.dm` and `editors/vscode/package.json`,
   and update the seed.
3. Run `sh tools/package.sh`. It builds an archive from committed files and
   tries it outside of the repository.
4. Push a tag such as `v0.3.0`. The release workflow builds all archives and
   attaches them to a draft release.
