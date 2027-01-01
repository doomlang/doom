# The doom command

`doom help` lists all commands, and `doom help build` shows the options of one.
This page explains what they do in more detail.

- [Running and building](#running-and-building)
- [Trying things out](#trying-things-out)
- [Tests and benchmarks](#tests-and-benchmarks)
- [Fixing and formatting](#fixing-and-formatting)
- [Output for scripts](#output-for-scripts)
- [GitHub Actions](#github-actions)
- [Documentation](#documentation)
- [Environment](#environment)

## Running and building

`doom run app.dm` builds a program and starts it. If nothing changed since the
last time, it starts right away. Everything after the file is passed to your
program: `doom run app.dm --port 80`.

`doom build` writes the program to the current directory, or to
`target/debug` inside a package. Add `--release` for an optimized one in
`target/release`. It takes longer to build and runs faster. Checks for overflow,
casts, and indexes stay on in both.

`--timings` shows how long each step takes. `doom install` builds an optimized
program and copies it to `~/.local/bin`, or to the directory in `DOOM_BIN`.
With a name, such as `doom install gui`, it takes the package from the registry.

## Trying things out

```sh
doom eval '(1..=10).reduce(1, (a, b) => a * b)'
echo 'println("hi");' | doom eval -
```

`doom eval` runs a piece of code without a file. You need no `main` and no
imports from the standard library. If the last line is an expression without a
semicolon, its value is printed. Code that only computes and prints runs inside
the compiler, which takes a few milliseconds.

`doom watch test` repeats a command whenever you save a source file. It works
with all commands.

## Tests and benchmarks

`doom test` finds the tests in all files below a directory and runs each file
in its own process, so a failed test does not stop the others.

`doom bench` runs the programs in `bench/` with optimizations. Measure functions
in them with `std/bench`:

```typescript
import { bench } from "std/bench";

function main(): void {
    const text = "a,b,c".repeat(100);
    bench("split", () => text.split(",").count());
}
```

## Fixing and formatting

`doom check` finds errors and warnings without building. For many of them the
compiler knows the solution, for example a missing import, a misspelled name, or
a `const` that should be a `let`. `doom fix` applies it.

`doom fmt` formats your files. `doom fmt --check` changes nothing and fails if a
file is not formatted, which is what you want in CI.

## Output for scripts

With `--json`, `check`, `eval`, `run`, and `test` print one JSON object. The
[page for agents](agents.md#results-as-json) describes its fields.

Colors and progress only appear in a terminal. `NO_COLOR=1` turns colors off,
and `CLICOLOR_FORCE=1` keeps them in a pipe.

## GitHub Actions

[`doomlang/setup-doom`](https://github.com/doomlang/setup-doom) installs DOOM in a
workflow. It takes the version that your `doom.toml` allows, and keeps compiled files
and packages in the cache of GitHub, so that later runs only build what changed.
Errors appear next to the code in pull requests.

```yaml
# .github/workflows/ci.yml
name: ci
on:
  push:
    branches: [main]
  pull_request:
permissions:
  contents: read
jobs:
  test:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v7
      - uses: doomlang/setup-doom@v1
      - run: doom fmt --check
      - run: doom check --locked
      - run: doom test
```

[Its README](https://github.com/doomlang/setup-doom#readme) explains all settings.

## Documentation

The documentation is installed with the compiler. `doom docs` lists the pages,
`doom docs guide` prints one, and `doom docs Vector.push` finds a function. In a
package, `doom docs pkg/NAME` describes a dependency.

`doom skill` teaches AI agents DOOM, in the current package or with `--global` in all
your projects. The [page for agents](agents.md) explains how.

`doom doc src` writes a reference for your own code, from the comments above
exported declarations.

## Getting a new version

`doom upgrade` installs the newest release over yours, and `doom upgrade --check` only
says whether there is one. DOOM never looks for new versions on its own.

```sh
doom upgrade
doom upgrade 0.5.0
```

With a number you get that version, also an older one. The new version replaces yours
once its checksum is right and it has started on your computer. If anything fails
before that, you keep what you have.

This works for a `doom` from the [installers](../installers/README.md). If you built it
yourself, get the new source with `git pull` and build it again. Packages have their own
command, `doom update`.

## Machine code

On Linux, macOS, and Windows, `doom run`, `doom test`, and `doom eval` write machine code
themselves, for x86-64 and ARM64. That takes a small part of the time that a C compiler
needs. `doom build` does the same on Linux and macOS, and describes the program to gdb and
lldb as it goes. Everything else goes through C: `doom build --release`, `doom bench`,
`doom build` on Windows, and programs for other processors. A program for graphics cards also
takes that way without being asked, and so does one with `--cflag`, or `doom build` with
libraries or C files on a Mac.

Both ways have to give the same results. If a program behaves differently with
`--backend c`, please [report it](https://github.com/doomlang/doom/issues). With
`--backend native`, `doom build` skips the C compiler everywhere, also for static libraries and
with `--freestanding`.

### Optimized programs

With `--release`, DOOM has an optimizer of its own. `doom run --release` and
`doom test --release` use it, so an optimized program starts almost as soon as an ordinary
one. `doom build --release` leaves the work to your C compiler, because Clang still makes
most programs a bit faster and smaller. If you would rather not wait for it:

```sh
doom build --release --backend native main.dm
```

Measure your own program with both if its speed matters to you. Async functions and
closures that own what they capture are not optimized by DOOM yet, and neither are the
vector types of `std/simd`. Programs that spend their time there want Clang.

### Without a C compiler

An installed DOOM brings its runtime ready-made, so `doom run`, `doom test`, `doom eval`, and
`doom build` work on a computer that has no C compiler, also with `--release`. On Windows, such a build has no
information for debuggers. You need a C compiler for

- `--backend c`, `--cflag`, and `--target`,
- packages with C files, `--link`, and imported C headers,
- programs for Windows that declare functions of the C library themselves,
- a DOOM that you built yourself, which compiles the runtime once.

On Macs with an Apple processor, `doom run` and `doom test` load such a program into a process of `doom` instead of
starting its file, because macOS takes a moment to check every new file. In a list of
processes it is called `doom @start`. The program does not notice.

## Environment

| Variable | What it sets |
|---|---|
| `DOOM_CC` | C compiler, `clang` by default |
| `DOOM_BACKEND` | `native` or `c`, as with `--backend` |
| `DOOM_CACHE` | where compiled objects and downloads are kept |
| `DOOM_HOME` | directory with `std` and `runtime`. An installed `doom` finds it by itself |
| `DOOM_DOWNLOADS` | where `doom upgrade` finds releases, for mirrors |
| `DOOM_REGISTRY` | registry for packages, `https://api.doompkg.org` by default |

If something does not work, run `doom doctor`. It shows these settings and builds
a small program to test them. `doom clean` deletes the results of builds in a
package, and `doom clean --all` also empties the cache.

## New programs start slowly on macOS

macOS inspects every new program before its first start, which takes 150 to 250
milliseconds. To avoid that, open *System Settings > Privacy & Security >
Developer Tools* and allow your terminal.
