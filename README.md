# DOOM

DOOM (Data-Oriented Optimizing Machine) is a systems programming language with
the look of TypeScript. It compiles to small native programs, frees memory
without a garbage collector, and checks at compile time that references stay
valid and threads do not race.

```typescript
import { readText } from "std/fs";
import { IoError } from "std/os";

function longest(text: str): str {
    let best = "";
    for (const line of text.lines()) {
        if (line.length > best.length) { best = line; }
    }
    return best;
}

function main(): Result<void, IoError> {
    const text = readText("README.md")?;
    println(`the longest line is "${longest(&text)}"`);
    return Ok();
}
```

The compiler, the standard library, and all tools are written in DOOM. The
project is young: the language can still change, and
[STATUS.md](STATUS.md) lists what is tested and what is missing.

## Highlights

- Ownership and borrowing with inferred lifetimes
- Generics, interfaces, enums with pattern matching, and `T | null` instead of
  null pointers
- Checked arithmetic and indexing in every build
- Threads, channels, and async functions, checked for data races
- Code that runs at compile time, reflection, and derived methods
- Portable SIMD vectors
- C headers imported directly: `import c "sqlite3.h";`
- Cross compilation, WebAssembly, and programs without an operating system
- One `doom` command with builds, tests, packages, a formatter, documentation,
  and a language server
- Made for AI agents too: `doom eval` runs a piece of code in milliseconds,
  and `doom docs` and `doom mcp` serve documentation that fits the installed
  version

## Install

A C compiler is the only requirement. Clang 21 to 23 and GCC 15 are tested,
and importing C headers needs Clang. Build from a checkout:

```sh
sh tools/bootstrap.sh
export PATH="$PWD/build:$PATH"
doom version
```

This compiles the checked-in C translation of the compiler, builds the
compiler from its DOOM source, and verifies that the result reproduces
itself. Set `CC` to choose the C compiler. There are no published binaries
yet, and `tools/package.sh` creates an archive.

## Use

```sh
doom run examples/shapes.dm              # build and run a file
doom build examples/shapes.dm --release  # optimize
doom init hello && cd hello              # start a package
doom run
doom test
doom fmt
```

`doom help` lists every command and option.

## Learn

- [Language guide](docs/guide.md)
- [Standard library](docs/std.md)
- [Packages](docs/packages.md) and the [registry server](registry/README.md)
- [AI agents](docs/agents.md)
- [Editors and debuggers](docs/editors.md)
- [Targets and cross compilation](docs/targets.md)
- [Examples](examples)
- [Status](STATUS.md) and [roadmap](ROADMAP.md)
- [Specification](DOOM_LANGUAGE_SPEC.md) and [design decisions](docs/adr/README.md)
- [How to contribute](CONTRIBUTING.md)

## License

[MIT](LICENSE)
