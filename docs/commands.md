# The doom command

What the commands do beyond the summary of `doom help`. `doom help COMMAND`
or `doom COMMAND --help` lists the options of one command with examples.

In a terminal, commands use colors, show progress when something takes longer
than a moment, and describe tests by file with the failures expanded. Scripts
and agents that read the output through a pipe get plain text that keeps its
format. `NO_COLOR=1` turns colors off, and `CLICOLOR_FORCE=1` keeps them in a
pipe.

## Running and building

`doom run app.dm` builds a program and starts it. The result stays in a
cache, so the next start of an unchanged program takes a few milliseconds.
Everything after the file belongs to the program: `doom run app.dm --port 80`.

`doom build` writes the program to the current directory, or to
`target/debug` and `target/release` inside a package. Programs are built for
fast compilation and debugging unless `--release` is given. Both check
overflow, casts, and indexes.

`--timings` shows where the time goes. `doom install` builds an optimized
program and copies it to `~/.local/bin`, or to the directory in `DOOM_BIN`.

## Trying things out

```sh
doom eval '(1..=10).reduce(1, (a, b) => a * b)'
echo 'println("hi");' | doom eval -
```

`doom eval` accepts statements and declarations in any order, prints the last
expression when it has no semicolon, and imports names of the standard
library by itself. Pieces of code that only compute and print run inside the
compiler. Everything else is compiled first. `--release` always compiles.

`doom watch run app.dm` repeats a command after every change of a source
file. It works with all commands, such as `doom watch test`.

## Tests and benchmarks

`doom test` finds the tests in all files below a directory and runs each file
in its own process. A failed test does not stop the others. `doom bench` runs
the programs in `bench/` with optimizations. `std/bench` measures functions in them:

```typescript
import { bench } from "std/bench";

function main(): void {
    const text = "a,b,c".repeat(100);
    bench("split", () => text.split(",").count());
}
```

## Fixing and formatting

`doom check` finds errors and warnings without building. Many errors come with
a fix, which `doom fix` applies: missing imports, misspelled names, and
missing `let`. `doom fmt` formats, `doom fmt --check` only reports.

## Machine-readable results

`check`, `eval`, `run`, and `test` print one JSON object with `--json`. The
page [for AI agents](agents.md) describes the fields and `doom mcp`.

## Documentation

`doom docs` lists the pages that are installed with the compiler, `doom docs
guide` prints one, and `doom docs Vector.push` finds a declaration. The library
reference comes from the installed sources, so it always fits the compiler.
`doom doc src` describes the declarations of your own files.

## Environment

| Variable | |
|---|---|
| `DOOM_CC` | C compiler, `clang` by default |
| `DOOM_CACHE` | where compiled objects and downloads are kept |
| `DOOM_HOME` | directory with `std` and `runtime`, found by itself in an installation |
| `DOOM_REGISTRY` | registry for packages, `https://api.doompkg.org` by default |

`doom doctor` shows these settings and builds a small program to test them.
`doom clean` deletes what builds of a package left, `doom clean --all` the
cache as well.

## New programs start slowly on macOS

macOS examines every new program before its first start, which takes 150 to
250 milliseconds. It does not do this for programs of a terminal that is
allowed under *Privacy & Security > Developer Tools* in the system settings.
