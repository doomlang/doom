# Contributing to DOOM

Thank you for helping. You do not need to know compilers to contribute. A clear
bug report, a better sentence in the guide, or an example that was missing all
make DOOM better.

Everyone here follows the [code of conduct](.github/CODE_OF_CONDUCT.md).

## Ways to help

- **You found a bug.** [Open an issue](https://github.com/doomlang/doom/issues/new/choose)
  with the smallest program that shows it.
- **You have an idea.** For a new language feature or a change to how something
  works, start a [discussion](https://github.com/doomlang/doom/discussions)
  before you write code. That way nobody spends a weekend on something that does
  not fit.
- **You want to fix something.** Small fixes need no discussion. Open a pull
  request. If you are looking for a start, try the issues marked
  [good first issue](https://github.com/doomlang/doom/labels/good%20first%20issue).
- **You found a security problem.** Please do not open an issue.
  [Report it in private](.github/SECURITY.md).

## Setting up

You need Git and Clang or GCC. On Windows, use the CLANG64 shell of
[MSYS2](https://www.msys2.org).

```sh
git clone https://github.com/doomlang/doom.git
cd doom
sh tools/bootstrap.sh
```

This creates `build/doom`. The compiler is written in DOOM, so a new one needs an
old one: the script starts with a copy of the compiler that was translated to C,
uses it to build the current sources, and checks that the result can build itself.

## Making a change

Build your version of the compiler next to the old one, and test with it:

```sh
build/doom build compiler/main.dm -o build/doom2
DOOM_TEST_BINARY=build/doom2 build/doom2 test tests
```

All tests take a few minutes. While you work, run only the ones you need, such as
`build/doom2 test tests/std/http.dm`.

Changes to the standard library need no new compiler. `build/doom` always reads
the files in `std`.

Before you open a pull request:

```sh
build/doom2 fmt compiler std tests/std tests/language
build/doom2 doc std -o docs/std.md
sh tools/skill.sh
```

The second command updates the reference, which is made from the comments in
`std`. Do not edit `docs/std.md` by hand. The third one copies `docs/agents.md` into
the skill for AI agents.

### Where things are

| Path | What it contains |
|---|---|
| `compiler/` | the compiler and the `doom` command |
| `std/` | the standard library. `std/core` works without an operating system |
| `runtime/` | the C code below the standard library |
| `packages/` | packages that this project maintains, such as `gui`. `packages/std` turns `std` into one |
| `bootstrap/` | the compiler, translated to C |
| `tests/language` `tests/std` | programs that must work |
| `tests/errors` | programs that must be rejected. `//! message` marks each expected error |
| `tests/tools` | tests of the `doom` command |
| `skills/` | the skill for AI agents that `doom skill` installs |
| `docs/` | the documentation. `docs/adr` has the reasons behind big decisions |
| `benchmarks/` `examples/` `editors/` `installers/` | what the names say |

### How the compiler works

A source file passes through these steps, which are also the names of files in
`compiler/`:

1. `lexer` and `parser` turn text into a tree, described in `ast`.
2. `compiler` and `typing` find out what names and types mean.
3. `lower`, `expr`, `statement`, `pattern`, `call`, and `async` check each
   function and turn it into simple instructions, described in `mir`.
4. `ownership` checks moves and borrows, and adds the code that frees values.
5. `comptime` runs what has to run while compiling.
6. `cgen` writes C, and `toolchain` starts the C compiler. For `doom run` and
   `doom test`, `native` writes machine code with the instructions in `arm64` or `x64`, and
   `assemble` puts the program together. `macho`, `elf`, and `coff` write an object file for
   the linker of the system. `linker` for Macs with an Apple processor and `elflink` for
   Linux add the runtime without it, and `start` runs the result on such a Mac.
   With `--release`, the passes that `optimize` lists improve the program first.
   [0083](docs/adr/0083-optimizer.md) describes them.

### Changing the language

The compiler and the standard library can only use what the translated copy in
`bootstrap/` understands. If you want to use a new feature in the compiler itself,
add the feature first, then update the copy, and use it after that:

```sh
cp build/doom2 build/doom
sh tools/update-seed.sh
sh tools/bootstrap.sh
```

Commit the update of `bootstrap/` separately. It is large, and nobody can review it
together with other changes.

Some tools write random programs for about a minute and report what goes wrong:

- `tools/fuzz.py` feeds damaged programs to the compiler. It is a good idea after changes
  to the parser.
- `tools/backends.py` compares machine code with what comes out of C, for changes to
  `native` or `cgen`. `tools/calls.py` does the same for calls between DOOM and C.
- `tools/loops.py` is for loops over lists, `tools/waits.py` for async functions and
  closures, and `tools/vectors.py` for `std/simd`.
- `tools/scans.py` compares release builds with debug builds, for indexes that move
  through a list. `tools/fields.py` does the same for work with fields of structs.

Set `DOOM_TEST_FLAGS=--release` to test the optimizer with those that compare with C.

## Pull requests

- Add a test that fails without your change. New features also need a test for a
  program that must be rejected.
- Update the documentation if users will notice the change, and add a line to
  "Unreleased" in the [changelog](CHANGELOG.md).
- Changes to the rules of the language also change the
  [specification](docs/spec.md), and need the agreement of a maintainer. Big
  decisions get a [record](docs/adr/README.md).
- Keep pull requests small. Two small ones are reviewed faster than a large one.
- Give the pull request a title such as `fix: keep comments after imports`. It
  becomes the commit message. The first word is one of `feat`, `fix`, `perf`,
  `refactor`, `test`, `docs`, `build`, `ci`, or `chore`.

You may use AI tools. You are responsible for what you send, so read it, test it,
and be able to explain it.

By contributing you agree that your work is published under the
[MIT license](LICENSE).

## Questions

Ask in [Discussions](https://github.com/doomlang/doom/discussions). If you maintain
DOOM, [the maintainers guide](docs/maintaining.md) explains releases and the
settings of the repository.
