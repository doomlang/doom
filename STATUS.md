# Implementation status

Version 0.3.0, December 2026. The language and library can still change
between versions.

## What works

- **Language.** Everything in the [guide](docs/guide.md): functions,
  closures, structs, enums, interfaces, generics, pattern matching, ownership
  with inferred lifetimes, compile-time code, derived methods, async
  functions, SIMD vectors, and 128-bit integers.
- **Library.** Text, collections, files, processes, TCP and UDP, HTTP/1.1,
  threads, channels, an async executor, JSON, TOML, CSV, hashing, encoding,
  dates, random numbers, and more. See the [reference](docs/std.md).
- **C.** Imported headers, exported functions, generated headers, static and
  shared libraries, structs, unions, callbacks, and variadic calls.
- **Tools.** Builds with a cache, tests, packages, a formatter, warnings,
  documentation, a language server, and support for gdb and lldb.
- **Self-hosting.** All of it is written in DOOM. `bootstrap/doom.c` starts
  the process, and `tools/bootstrap.sh` proves that the compiler reproduces
  its own translation.

## Platforms

| Platform | How it was tested |
|---|---|
| macOS, ARM64 | all tests, `--release`, address and undefined behavior sanitizers |
| Linux, ARM64 (Alpine) | bootstrap and all tests with Clang, language and library with GCC, thread sanitizer |
| Linux, x86-64 (Alpine) | the same, in an emulator |
| Windows, x86-64 | cross-compiled language and library tests with Wine. The compiler itself runs and produces the same output. Not tested on Windows itself |
| WebAssembly (WASI) | language and library tests with Node.js, without threads, processes, and sockets |
| RISC-V without an operating system | the program in `examples/bare-metal` in an emulator |

Tested C compilers are Apple Clang 21, Clang 23, and GCC 15. The workflows in
`.github` cover the same ground but have not run yet, because nothing has been
pushed since they were written.

## Limits

- Checking runs on one thread and from the beginning for every build. The
  compiler itself, about 14000 lines, takes 0.4 s when nothing changed.
- `std/http` has no encryption. Put a proxy in front of servers.
- The async executor uses one thread. Looking up a host name blocks it.
- Imported headers leave out inline functions, `long double`, and global
  variables, and importing needs Clang.
- Rename in editors covers names that stay inside one file.
- There is no hosted package registry.
- The borrow checker and the `unsafe` code of the library have tests but no
  independent review. Do not rely on them for security yet.

## Differences from the specification

The [specification](DOOM_LANGUAGE_SPEC.md) describes goals. These parts are
different or missing:

| Specification | Implementation |
|---|---|
| Rust bootstrap, bytecode VM, Cranelift, and LLVM | one backend that writes C, see [0028](docs/adr/0028-compiler-in-doom-with-a-c-seed.md) |
| `doom emit --kind bytecode\|hir\|mir\|ssa` | `doom build --emit c\|obj\|lib\|shared\|header` |
| `doom run` in a VM | builds a program and starts it |
| `f16` | missing |
| `@gpu kernel` and `--compiler-device` | missing. GPU experiments ended with the Rust bootstrap |
| allocator parameters | one global allocator and `std/arena` |
| storing into parts of a variable without a value | `let x: T;` needs a complete value first |

## Tests

`doom test tests` runs all of them: `tests/language` and `tests/std` check
behavior, `tests/errors` checks messages for programs that must be rejected,
and `tests/tools` runs the command line tool, including every example in the
guide.

`tools/fuzz.py` feeds damaged programs to the compiler and the formatter. The
last runs, about 200000 programs, found four defects, which are fixed, and ended
without new ones.
