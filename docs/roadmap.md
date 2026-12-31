# Roadmap

What we plan to work on, roughly in this order. There are no dates, and the
list changes with what people need. If something is missing, start a
[discussion](https://github.com/doomlang/doom/discussions).

The [status page](status.md) has what already works.

## Next

- **Check types on several cores.** It is the only part of a build that still
  uses one.
- **Remember results between checks**, so that a small change in a large
  project does not check everything again.
- **The VS Code extension in the marketplace.** For now you package it
  yourself.

## Later

- Data that stays on the graphics card between two kernels
- The number type `f16`
- Icons next to the clock, notifications, and installers for programs with
  windows
- Allocators that you pass to collections

## Before 1.0

- A review of the borrow checker, of `unsafe` code in the standard library, and
  of `std/crypto` by people who did not write them
- A promise about which programs keep compiling with newer versions

## Not planned

- A garbage collector
- Classes and inheritance
- Exceptions
- Textual macros

## Done so far

The language, its standard library, and a compiler that is written in DOOM and
builds itself. Packages with a [public registry](https://doompkg.org), and one
for [desktop applications](../packages/gui/README.md). A
formatter, a language server, and support for debuggers. Builds for Linux,
macOS, Windows, WebAssembly, and systems without an operating system. The
[changelog](../CHANGELOG.md) has the details.
