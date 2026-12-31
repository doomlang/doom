<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/doom-mascot-dark.svg">
    <img src="assets/doom-mascot-light.svg" alt="DOOM" width="160">
  </picture>
</p>

<h1 align="center">DOOM</h1>

<p align="center">
  <b>Systems programming at the speed of thought.</b><br>
  A systems language with the syntax of TypeScript and memory safety without a garbage collector.
</p>

<p align="center">
  <a href="https://doom-lang.org">Website</a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="docs/std.md">Standard library</a> ·
  <a href="https://doompkg.org">Packages</a> ·
  <a href="examples">Examples</a>
</p>

<p align="center">
  <a href="https://github.com/doomlang/doom/actions/workflows/ci.yml"><img src="https://github.com/doomlang/doom/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

---

DOOM is for programs that you would write in C, C++, Rust, or Zig: servers,
command line tools, [desktop applications](packages/gui/README.md), games, and
firmware. If you know TypeScript, you can read it
today. It compiles to small native programs, and the compiler catches use after
free, null pointers, and data races before the program runs.

This is a web service that stores notes as JSON. It needs nothing but the
standard library:

```typescript
import { AsyncListener, run } from "std/async";
import { Request, Response, serve } from "std/http";
import { FromJson, ToJson } from "std/json";
import { IoError } from "std/os";

struct Note implements Clone, FromJson, ToJson {
    title: String;
    done: bool | null;
}

function answer(notes: &mut Vector<Note>, request: &Request): Response {
    if (request.method != "POST") { return Response.json(200, notes); }
    return match (request.decode<Note>()) {
        Ok(note) => {
            notes.push(note.clone());
            Response.json(201, note)
        },
        Err(error) => Response.text(400, &error),
    };
}

function main(): Result<void, IoError> {
    const listener = AsyncListener.bind("127.0.0.1", 8080)?;
    let notes = Vector<Note>.new();
    return run(serve(listener, move (request) => answer(&mut notes, &request)));
}
```

> [!NOTE]
> DOOM has not reached version 1.0. It is good for experiments and side projects. The
> language can still change, and nobody outside the project has reviewed its
> safety checks yet. [What works and what doesn't](docs/status.md)

## Install

**macOS and Linux**

```sh
curl -fsSL https://doom-lang.org/install.sh | sh
```

**Windows**

```powershell
irm https://doom-lang.org/install.ps1 | iex
```

You also need a C compiler, since DOOM uses it to create programs: Clang 14 or
newer, or GCC 11 or newer. The installer tells you how to get one. If you want
to read the scripts first or uninstall DOOM, look in [`installers`](installers).

The installers download a [release](https://github.com/doomlang/doom/releases).
If there is none for your system, build DOOM yourself. It takes about a minute
and needs only the C compiler:

```sh
git clone https://github.com/doomlang/doom.git
cd doom
sh tools/bootstrap.sh
export PATH="$PWD/build:$PATH"
```

## Your first program

```sh
doom new hello
cd hello
doom run
```

`doom run` builds and starts the program, `doom test` runs its tests, and
`doom build --release` creates an optimized binary. From here, the
[guide](docs/guide.md) takes you through the language.

## What you get

**Memory safety without lifetimes to write.** Values have one owner and are
freed when it goes away. The compiler works out how long references live, so
there is no syntax for it.

**Checks that stay on.** Integer overflow and bad indexes stop the program with
the file and line, in release builds too.

**A fast compiler.** Checking a small program takes 4 milliseconds, and a
project of 252,000 lines takes 0.2 seconds.

**One tool.** `doom` builds, tests, formats, and documents your code, manages
packages, compiles for other systems, and runs a language server for your editor.

**A large standard library.** It has HTTP/2, TLS, WebSockets, JSON, async
functions, threads, regular expressions, compression, and more. Your program
contains only the parts it uses.

**C libraries without bindings.** Write `import c "sqlite3.h";` and call the
functions.

**Code for the graphics card.** A `kernel` is a function that runs for every
index of an array, on all processor cores or on the graphics card, whichever is
faster.

## Speed

Processor time in seconds on an Apple M5, the median of 5 runs. Less is better.

| | DOOM | C | Rust | Go |
|---|---:|---:|---:|---:|
| Many small allocations | **0.26** | 0.55 | 0.56 | 1.01 |
| Sorting 10 million numbers | **0.05** | | 0.11 | 0.63 |
| Reading and writing JSON | **0.60** | | | 2.38 |
| Writing and splitting text | **0.23** | | 0.25 | 0.39 |
| Floating point numbers | **0.09** | 0.13 | **0.09** | 0.14 |
| Array accesses | 0.15 | 0.15 | 0.15 | **0.14** |
| Text and hash maps | 0.15 | | **0.13** | 0.16 |
| Recursive calls | 0.61 | **0.37** | **0.37** | 0.56 |

DOOM loses the last row because it checks every addition for overflow. Rust
takes 0.64 seconds with the same checks. These are small programs on one
machine, so measure your own before you decide. The
[benchmarks](benchmarks/README.md) explain each number and how to repeat them.

## In GitHub Actions

```yaml
- uses: actions/checkout@v7
- uses: doomlang/setup-doom@v1
- run: doom test
```

[setup-doom](https://github.com/doomlang/setup-doom) installs the version that your
`doom.toml` allows, and caches compiled files and packages.

## Working with AI agents

Coding agents can use the same tool you do. `doom check --json` gives them
errors with suggested fixes, `doom eval` runs a piece of code in milliseconds,
and `doom docs` has the documentation of the version you installed. `doom mcp`
offers all of it over the Model Context Protocol.

Run `doom skill` in your project, and agents such as Claude Code, Codex, and Cursor
know all of this and the language itself from the start. See
[how to connect an agent](docs/agents.md).

## Documentation

| | |
|---|---|
| [Guide](docs/guide.md) | Learn the language with examples |
| [Standard library](docs/std.md) | Every module and function |
| [Commands](docs/commands.md) | What `doom` can do |
| [Packages](docs/packages.md) | Use and publish packages |
| [Targets](docs/targets.md) | Other systems, WebAssembly, and bare metal |
| [Editors](docs/editors.md) | VS Code, Neovim, Helix, and debuggers |
| [Specification](docs/spec.md) | The exact rules of the language |
| [Status](docs/status.md) and [roadmap](docs/roadmap.md) | Known limits and plans |

## Getting involved

Questions go to [Discussions](https://github.com/doomlang/doom/discussions),
and bugs to [Issues](https://github.com/doomlang/doom/issues). If you want to
change something yourself, [CONTRIBUTING.md](CONTRIBUTING.md) helps you get
started. Please report security problems [in private](.github/SECURITY.md).

## The name

DOOM stands for Data-Oriented Optimizing Machine. The project has nothing to do
with the video game or its makers.

DOOM is available under the [MIT license](LICENSE).
