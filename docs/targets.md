# Other systems and cross compilation

You can build programs for another system than your own. `--target` names it, and
`--cc` the C compiler that can build for it. The easiest one to get is
[Zig](https://ziglang.org), since `zig cc` contains the headers and libraries of
most systems:

```sh
doom build app.dm --release --target x86_64-linux-musl --cc "zig cc"
doom build app.dm --release --target x86_64-windows-gnu --cc "zig cc"
doom build app.dm --release --target wasm32-wasi --cc "zig cc"
```

To run or test such a program, name a command that can start it with `--runner`:

```sh
doom test tests --target wasm32-wasip1 --cc "$WASI_SDK/bin/clang" --runner "wasmtime run --dir=."
```

## What works where

| System | Standard library | Notes |
|---|---|---|
| Linux, x86-64 and ARM64 | complete | glibc 2.35 or newer, or musl. With musl you can link everything into one file |
| macOS, ARM64 and x86-64 | complete | |
| Windows, x86-64 and ARM64 | complete | needs Clang or `zig cc`, see [Windows](#windows) |
| WASI | no threads, processes, or sockets | functions that need them return `IoError.Unsupported` |
| no operating system | `std/core`, text, collections, and other modules without I/O | see [bare metal](../examples/bare-metal/README.md) |

The [status page](status.md#platforms) says how each one is tested.

## Windows

`doom run` and `doom test` need no C compiler with an installed DOOM. Everything else does.
Every Clang for Windows works, and each one brings or needs different libraries:

- Clang from [llvm.org](https://github.com/llvm/llvm-project/releases), also
  `winget install LLVM.LLVM`, uses the linker and libraries of Visual Studio.
  Install the
  [Build Tools](https://visualstudio.microsoft.com/visual-cpp-build-tools/) with
  "Desktop development with C++".
- [LLVM-MinGW](https://github.com/mstorsjo/llvm-mingw), Clang from
  [MSYS2](https://www.msys2.org), and `zig cc` have everything with them.

DOOM asks the compiler which kind it is, so there is nothing to set. The compiler
of Visual Studio itself, `cl`, is not supported.

With the linker of Visual Studio, a shared library `shapes.dll` comes with a file
`shapes.lib`, and C programs link to that one. Only functions with
`export extern "C"` are visible outside.

## Differences between systems

- Paths use `/` everywhere. Windows accepts it, and functions that return
  paths convert `\`.
- Text is UTF-8 everywhere, including file names, arguments, and environment
  variables on Windows.
- `Command` does not use a shell. Programs differ, so `sh` is not available
  on Windows.
- Compile-time code cannot ask for the size of a type that holds pointers when
  you build for a target with 32-bit pointers.
- Encrypted connections use the library of the system: Secure Transport on
  macOS, Schannel on Windows, and OpenSSL elsewhere. OpenSSL has to be
  installed where the program runs. WASI has no encrypted connections.
- C types follow the target: `long` in an imported header has 32 bits on
  Windows and 64 bits on 64-bit Linux and macOS.

`system()` and `processor()` from `std/os` tell a program where it runs.

## Libraries for other languages

DOOM can also build a library that C, and every language that can call C, can
use. Mark the functions with `export extern "C"`.

```sh
doom build shapes.dm --emit header     # shapes.h
doom build shapes.dm --emit lib        # libshapes.a
doom build shapes.dm --emit shared     # libshapes.so, .dylib, or .dll
```
