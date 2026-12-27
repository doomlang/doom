# DOOM standard library

This directory holds standard-library modules written in DOOM. The bootstrap
also exposes built-in modules implemented by the compiler and execution
backends. Import either kind using its `std/...` name.

| Module | Operations | Implementation |
|---|---|---|
| `std/ascii` | `isSpace`, `isDigit`, `isIdentifierStart`, `isIdentifierContinue` | [DOOM source](ascii.dm) |
| `std/bytes` | Program arguments and owned, growable byte buffers | Compiler intrinsics with [native buffer support](../runtime/bytes.c) |
| `std/fs` | `openRead`, `openWrite`, `readByte`, `writeByte`, `canonicalPath` | Compiler intrinsics for owned file handles and paths |
| `std/io` | `println`, `printBytes` | Standard output intrinsics |
| `std/simd` | `i32x4`, `addWrap`, `bitAnd`, `bitOr`, `bitXor`, `lane` | Four-lane integer operations with native lowering and a scalar VM implementation |

The Rust compiler registers built-ins in
[semantic.rs](../bootstrap/rust/src/semantic.rs). The DOOM-written compiler
registers them in [intrinsics.dm](../compiler/semantic/intrinsics.dm). VM-only
execution uses [the Rust VM](../bootstrap/rust/src/vm.rs).

For a CLI, `argCount()` returns the number of arguments excluding the
program name. `argBytes(index)` returns a new buffer containing a UTF-8
argument. Check the count before using a zero-based index. `printBytes(buffer)`
writes the exact buffer contents to stdout without consuming it or appending
a newline. `println("literal")` writes a literal followed by a newline.
See the [CLI example](../examples/cli.dm).

`printBytes` is available in bytecode version 15. Use a current bootstrap
to run artifacts that contain it. The current VM continues to read older
supported bytecode versions.
