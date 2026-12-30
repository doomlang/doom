<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/doom-mascot-dark.svg">
    <img src="assets/doom-mascot-light.svg" alt="DOOM" width="160">
  </picture>
</p>

<h1 align="center">DOOM</h1>

<p align="center">
  <b>Systems programming at the speed of thought.</b><br>
  Reads like TypeScript. Runs on bare metal. Finds the bug before you run it.
</p>

<p align="center">
  <a href="https://doom-lang.org">Website</a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="docs/std.md">Library</a> ·
  <a href="https://doompkg.org">Packages</a> ·
  <a href="examples">Examples</a>
</p>

---

Fast languages make you wait, and friendly languages make you pay at run time.
DOOM is a systems language that does neither: the syntax you already know,
native programs of a few dozen kilobytes, no garbage collector, no null, no
data races, and a compiler that answers in milliseconds.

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

A web service with typed JSON, in one file, with nothing to install but the
language. The compiler frees what is no longer needed and proves that nothing
is used after it is gone. You never write a lifetime.

## Why DOOM

**You already know the syntax.** Functions, arrow functions, template
literals, `import`, `interface`, `T | null`. What is new are types with exact
sizes and a compiler that knows who owns a value.

**Mistakes surface before the program runs.** Use after free, null pointers,
data races, forgotten errors, and missing cases are compile errors. Overflow
and bad indexes stop the program instead of corrupting it, in release builds
too.

**The answer is there when you look up.** Checking a small program takes 4
milliseconds, and checking 252,000 lines takes 0.2 seconds. A program that did
not change starts in 5.

**One command is the whole toolchain.** `doom` builds, tests, benchmarks,
formats, lints, documents, publishes packages, cross-compiles, and speaks to
your editor. The download is about one megabyte.

**Your graphics card is one keyword away.** A `kernel` is an ordinary function
that runs for every index. Threads start with the work, and the graphics card
takes over when that is faster. Checks stay on there too.

**Batteries that weigh nothing.** HTTP/2, TLS, WebSockets, JSON, async,
threads, regular expressions, compression, cryptography, SIMD, and more come
with the language. Programs contain only what they use.

**C is a neighbor.** `import c "sqlite3.h";` is all it takes to call a C
library.

## Built for AI agents, first

Agents write a growing share of all code, and most languages leave them
guessing. DOOM gives them the loop they need:

```sh
doom eval '(1..=10).filter((n) => *n % 2 == 0).sum()'   # an answer in milliseconds
doom check --json                                       # errors as data, with fixes
doom fix                                                # apply those fixes
doom docs "http server"                                 # documentation of this exact version
doom mcp                                                # all of it for any MCP client
```

No stale training data, because the documentation is inside the tool. No
minute-long builds between attempts. No silent corruption when an attempt is
wrong. [How to connect an agent](docs/agents.md)

## Fast where it counts

Processor time in seconds on an Apple M5, the median of 5 runs. Less is
better.

| | DOOM | C | Rust | Go |
|---|---:|---:|---:|---:|
| Many small allocations | **0.26** | 0.55 | 0.56 | 1.01 |
| Sorting 10 million numbers | **0.05** | | 0.11 | 0.63 |
| Reading and writing JSON | **0.60** | | | 2.38 |
| Writing and splitting text | **0.23** | | 0.25 | 0.39 |
| Floating point numbers | **0.09** | 0.13 | 0.09 | 0.14 |
| Array accesses | 0.15 | 0.15 | 0.15 | **0.14** |
| Text and hash maps | 0.15 | | **0.13** | 0.16 |
| Recursive calls | 0.61 | **0.37** | 0.37 | 0.56 |

The last row is the price of checking every addition for overflow, and Rust
takes 0.64 with the same checks. We publish the rows we lose, too.
[All numbers and how they were made](website/performance.md)

## Install

macOS and Linux:

```sh
curl -fsSL https://doom-lang.org/install.sh | sh
```

Windows:

```powershell
irm https://doom-lang.org/install.ps1 | iex
```

DOOM uses the C compiler of your system to create programs. Clang 14 or newer
and GCC 11 or newer work. The installer tells you how to get one if it is
missing, and [`installers`](installers) has the scripts to read and to
uninstall.

Then:

```sh
doom init hello && cd hello
doom run
```

### Build from source

Needs only a C compiler, and is the way to go until the first release is
published:

```sh
git clone https://github.com/doomlang/doom.git && cd doom
sh tools/bootstrap.sh
export PATH="$PWD/build:$PATH"
```

The compiler is written in DOOM. The script builds it from a checked-in C
translation, lets it build itself, and proves that the result is the same.

## Learn more

| | |
|---|---|
| [Language guide](docs/guide.md) | everything about the language |
| [Standard library](docs/std.md) | every function |
| [Commands](docs/commands.md) | what `doom` can do |
| [Packages](docs/packages.md) | dependencies and publishing |
| [Targets](docs/targets.md) | cross compilation, WebAssembly, bare metal |
| [Editors](docs/editors.md) | VS Code, Vim, and others |
| [Specification](DOOM_LANGUAGE_SPEC.md) | and the [decisions](docs/adr/README.md) behind it |
| [Status](STATUS.md) | what is tested and what is missing |
| [Roadmap](ROADMAP.md) | what comes next |

DOOM is at version 0.3. It is young, and the language can still change before
1.0. [Contributions](CONTRIBUTING.md) are welcome.

DOOM stands for Data-Oriented Optimizing Machine and has nothing to do with
the video game. [MIT license](LICENSE)
