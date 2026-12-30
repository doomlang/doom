---
title: Get started
description: Install DOOM, run the first program, and set up an editor.
path: /start
order: 3
---

# Get started

## Install

You need Clang 21 or newer, or GCC 15. On macOS, `xcode-select --install`
brings it.

```sh
git clone https://github.com/doomlang/doom.git
cd doom
sh tools/bootstrap.sh
export PATH="$PWD/build:$PATH"
doom doctor
```

The script compiles the compiler twice: first from checked-in C code, and then
from its DOOM source. It takes a few seconds. `doom doctor` tells whether
everything works.

There are no published binaries yet.

## The first program

```sh
doom init hello
cd hello
doom run
```

The program is in `src/main.dm`:

```typescript
function main(): void {
    println("Hello, world!");
}
```

Change it, and run it again. `doom watch run` does that for you after every
change.

## Try something without a file

```sh
doom eval '(1..=10).filter((n) => *n % 2 == 0).sum()'
```

## Test

Write tests next to the code:

```typescript
function double(value: i32): i32 { return value * 2; }

test "doubling" {
    assert(double(4) == 8);
}
```

`doom test` finds and runs them.

## Build for others

```sh
doom build --release
```

This writes one program to `target/release`. It needs nothing but the C
library of the system.

## Set up an editor

Syntax colors for VS Code, Vim, and others are in the `editors` directory, and
`doom lsp` provides errors, completion, and navigation to every editor with
support for language servers. See [editors](../docs/editors.md).

## Next

- [The tour](tour.md) shows the language in ten minutes
- [The guide](../docs/guide.md) explains all of it
- [The library](library.md) lists what is already there
