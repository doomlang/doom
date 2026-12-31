# 0057 Publish the standard library as a package

A fix in the standard library used to reach people only with a new compiler.

## Decision

- Every installation keeps its own copy of `std`. Projects that say nothing use
  that copy and need no network.
- The registry has a package named `std` with the same files. A project that
  depends on it uses that version instead. Imports stay `"std/..."`.
- The package contains `std` and `runtime`, because both change together.
- A program has one standard library. If its packages ask for several versions,
  the newest is used. If those versions are not compatible, building fails.
- Major and minor version are those of the compiler. The patch number counts
  the releases of the library.
- Every package can name the compilers it works with: `doom = "^0.3.2"` under
  `[package]`. Others stop with a message before they compile anything.

## Reasons

- Text, collections, and `Option` are types that everybody exchanges. With two
  copies in a program, a `String` of one would not fit the other. This is
  different for ordinary packages, where two versions can live side by side.
- The compiler knows some functions of the library by name. A version number
  shared with the compiler shows which ones fit.

## Consequences

- Changes to `std` between two minor versions of the compiler have to work with
  the oldest compiler that `packages/std/doom.toml` names. The release workflow
  tests that.
- `doom docs` and `doom eval` always use the installed copy.
