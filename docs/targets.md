# Targets and cross compilation

`--target` names another system and `--cc` the C compiler for it. `zig cc`
brings the headers and libraries of most systems, which makes it the easiest
choice.

```sh
doom build app.dm --release --target x86_64-linux-musl --cc "zig cc"
doom build app.dm --release --target x86_64-windows-gnu --cc "zig cc"
doom build app.dm --release --target wasm32-wasi --cc "zig cc"
```

`--runner` starts programs for another system through a command, which makes
`doom run` and `doom test` work for them:

```sh
doom test tests --target wasm32-wasip1 --cc "$WASI_SDK/bin/clang" --runner "wasmtime run --dir=."
```

| System | Library | Notes |
|---|---|---|
| Linux, x86-64 and ARM64 | complete | glibc or musl, see [0046](adr/0046-oldest-linux.md) for the oldest systems. musl can link everything into one file |
| macOS, ARM64 and x86-64 | complete | |
| Windows, x86-64 | complete | built with MinGW Clang or `zig cc`. The Microsoft compiler is not supported |
| WASI | no threads, processes, or sockets | these return `IoError.Unsupported` |
| no operating system | `std/core`, text, collections, and other modules without I/O | see [bare metal](../examples/bare-metal/README.md) |

[STATUS.md](../STATUS.md) says how each one is tested.

## Differences between systems

- Paths use `/` everywhere. Windows accepts it, and functions that return
  paths convert `\`.
- Text is UTF-8 everywhere, including file names, arguments, and environment
  variables on Windows.
- `Command` does not use a shell. Programs differ, so `sh` is not available
  on Windows.
- Compile-time code runs with 64-bit pointers. On targets with shorter ones,
  the size of a type that holds pointers is an error there.
- Encrypted connections use the system: Secure Transport on macOS and OpenSSL
  elsewhere, which is loaded when it is needed. Windows and WASI have none.
- C types follow the target: `long` in an imported header has 32 bits on
  Windows and 64 bits on 64-bit Linux and macOS.

`system()` and `processor()` from `std/os` tell a program where it runs.

## Libraries for other languages

```sh
doom build shapes.dm --emit header     # shapes.h
doom build shapes.dm --emit lib        # libshapes.a
doom build shapes.dm --emit shared     # libshapes.so, .dylib, or .dll
```
