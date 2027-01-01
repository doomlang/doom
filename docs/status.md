# Status

What you can rely on in version 0.5, and what you should know before you use
it. DOOM is young. It suits experiments, tools, and side projects. Do not trust
it yet with something that has to be secure or must not break after an update.

## Platforms

| System | What is tested |
|---|---|
| macOS, ARM64 and x86-64 | everything |
| Linux, x86-64 and ARM64 | everything, with glibc on Ubuntu 22.04 and 24.04. Alpine with musl was tested by hand |
| Windows, x86-64 | everything, with Clang from MSYS2 and from LLVM |
| Windows, ARM64 | the language and the standard library, with Clang from LLVM |
| x86-64 and ARM64 without an operating system | a small program in an emulator |
| WebAssembly (WASI) | the language and the standard library, without threads, processes, and sockets |
| RISC-V without an operating system | the [bare metal example](../examples/bare-metal/README.md) in an emulator, by hand |

Apart from what is marked, these tests run for every change. On Linux, they also
run with GCC, with the address, undefined behavior, and thread sanitizers of
Clang, and with kernels on OpenCL.

Clang 14 to 23 and GCC 11 to 15 are known to work.

The package [`gui`](../packages/gui/README.md) opens real windows in its tests, on
macOS 15, Windows Server 2022 and 2025, and Ubuntu 22.04 and 24.04. They also build
installers with its command, install them, and let the program update itself.

## Known limits

**Safety.** The borrow checker, the `unsafe` code in the standard library, and
`std/crypto` have many tests, but nobody outside the project has reviewed them.

**Builds.** Types are checked on one core, and every check starts from the
beginning. For most projects this takes a fraction of a second.

**Encrypted connections.** macOS supports TLS up to version 1.2 through the
library that `std/tls` uses, and servers there cannot offer HTTP/2 over TLS.
WebAssembly has no encrypted connections.

**Graphics cards.** Kernels need OpenCL to use one. The only card we tested is
the one in an Apple M5. If two calls of a kernel write the same element, the
compiler does not notice.

**Async.** An executor uses one thread. `AsyncStream.connect` blocks it, and
`connectWithin` does not.

**C headers.** Importing a header needs Clang, even if you build with GCC.
Inline functions, `long double`, and thread-local variables are left out.

**Compile-time code** cannot use 128-bit integers.

**Editors.** Rename refuses names that appear in a generic function that nothing
calls yet, and methods that an interface asks for.

The specification lists [parts of the design](spec.md#planned-features) that
the compiler does not support yet.

## Found something else?

Please [open an issue](https://github.com/doomlang/doom/issues/new/choose), even
if you are not sure that it is a bug.
