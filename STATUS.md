# Implementation status

Version 0.3.0, December 2026. The language and library can still change
between versions.

## What works

- **Language.** Everything in the [guide](docs/guide.md): functions,
  closures, structs, enums, interfaces, generics, pattern matching, ownership
  with inferred lifetimes, compile-time code, derived methods, async
  functions, SIMD vectors, 128-bit integers, and kernels for
  graphics cards.
- **Library.** Text, regular expressions, collections, big integers, files,
  processes, TCP and UDP, encrypted clients and servers, HTTP/1.1 and HTTP/2,
  WebSockets, threads, channels,
  an async executor, JSON, TOML, CSV, compression, hashing, encryption,
  logging, measurements, dates, time zones, random numbers, and more. See the
  [reference](docs/std.md).
- **C.** Imported headers, exported functions, generated headers, static and
  shared libraries, structs, unions, callbacks, and variadic calls.
- **Tools.** Builds with a cache, tests, packages, a [registry
  server](https://github.com/doomlang/registry-server), a formatter, warnings, documentation, a
  language server, support for gdb and lldb, and commands and a protocol
  server for [AI agents](docs/agents.md).
- **Self-hosting.** All of it is written in DOOM. `bootstrap/doom.c` starts
  the process, and `tools/bootstrap.sh` proves that the compiler reproduces
  its own translation.

## Platforms

| Platform | How it was tested |
|---|---|
| macOS, ARM64 | all tests, `--release`, address, undefined behavior, and thread sanitizers |
| Linux, ARM64 (Alpine, Ubuntu 22.04 and 24.04) | bootstrap and all tests with Clang, language and library with GCC, library with `--release`, kernels with OpenCL on the processor (PoCL) |
| Linux, x86-64 (Alpine) | bootstrap, language, and library with Clang, in an emulator |
| Windows, x86-64 | cross-compiled language and library tests with Wine. The compiler itself runs and produces the same output. Not tested on Windows itself |
| WebAssembly (WASI) | language and library tests with Wasmtime, without threads, processes, and sockets |
| RISC-V without an operating system | the program in `examples/bare-metal` in an emulator |

Tested C compilers are Apple Clang 21, Clang 14, 18, and 23, and GCC 11, 13, and 15. The workflows in
`.github` cover the same ground but have not run yet, because nothing has been
pushed since they were written.

## Limits

- Checking starts from the beginning for every build, and types are checked on
  one thread.
- `std/tls` ends at TLS 1.2 on macOS, where servers also cannot offer HTTP/2 on
  encrypted connections. It does not work on WASI. The code for Windows has
  never run, because Wine lacks what it needs.
- Kernels need OpenCL to use a graphics card. They were tested with the one of
  an Apple M5 only. The compiler does not find two calls that change the same
  element.
- Compile-time code cannot use 128-bit integers.
- The async executor uses one thread. Looking up a host name blocks it.
- Imported headers leave out inline functions, `long double`, and variables of
  one thread, and importing needs Clang.
- Rename in editors covers names that stay inside one file.
- The registry server and its website exist in repositories of their own, but
  they are not deployed yet.
- The borrow checker and the `unsafe` code of the library have tests but no
  independent review. The same is true for `std/crypto`. Do not rely on them
  for security yet.

## Differences from the specification

The [specification](DOOM_LANGUAGE_SPEC.md) describes goals. These parts are
different or missing:

| Specification | Implementation |
|---|---|
| Rust bootstrap, bytecode VM, Cranelift, and LLVM | one backend that writes C, see [0028](docs/adr/0028-compiler-in-doom-with-a-c-seed.md) |
| `doom emit --kind bytecode\|hir\|mir\|ssa` | `doom build --emit c\|obj\|lib\|shared\|header` |
| `doom run` in a VM | builds a program and starts it |
| `f16` | missing |
| `@gpu kernel` and devices | `kernel` and `dispatch`, see [0055](docs/adr/0055-kernels.md) |
| `--compiler-device` | missing. The compiler uses threads, which were faster, see [0043](docs/adr/0043-threads-instead-of-a-gpu.md) |
| allocator parameters | one global allocator and `std/arena` |
| storing into parts of a variable without a value | `let x: T;` needs a complete value first |

## Tests

`doom test tests` runs all of them: `tests/language` and `tests/std` check
behavior, `tests/errors` checks messages for programs that must be rejected,
and `tests/tools` runs the command line tool, including every example in the
guide.

`tools/fuzz.py` feeds damaged programs to the compiler and the formatter. The
last runs, about 220000 programs, found four defects, which are fixed, and ended
without new ones.
