# DOOM

DOOM (Data-Oriented Optimizing Machine) is an independent systems programming
language project. See the [language specification](DOOM_LANGUAGE_SPEC.md),
[implementation status](STATUS.md), and [roadmap](ROADMAP.md).

## Build and test

Install Rust 1.88 or newer with Cargo, rustfmt, and Clippy. Native linking
uses the host C toolchain. LLVM release builds and their native tests require
Clang.

```sh
cargo build --locked --workspace
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
```

See the [release checklist](docs/release-checklist.md) for host and
self-host verification. To assemble and test a local release candidate
on macOS ARM64, Linux x86-64, or Linux ARM64, run
`./tools/stage-release.sh target/doom-candidate`
from a checkout with committed release inputs.

## Check and run a program

```sh
cargo build --locked --workspace
./target/debug/doom check examples/fibonacci.dm
./target/debug/doom run examples/fibonacci.dm
echo "$?"
```

The example returns process exit status **55**. VM execution requires
`function main(): i32`. The `check` command also accepts modules without an
entry point. `doomc` and `doom-bootstrap` accept the same commands.

```sh
./target/debug/doom emit --kind bytecode examples/fibonacci.dm
./target/debug/doom emit --kind bytecode examples/fibonacci.dm -o fibonacci.dvm
./target/debug/doom run fibonacci.dvm
echo "$?"
```

The first command prints a register-instruction listing. Use `--kind ir` for
the same listing before serialization. The binary output command requires a
new `.dvm` path. Running the artifact also returns 55.

## Standard library and CLI example

The [standard library](std/README.md) includes DOOM modules for byte
buffers, ASCII text, signed decimal conversion, POSIX paths, bounded file
I/O, growable integer vectors, binary hex encoding, UTF-8 scalar processing,
CSV fields, and checked binary word codecs. Both compilers support recoverable bounded reads and
exclusive file creation. The compiler supplies `std/bytes`, `std/fs`,
`std/io`, and `std/simd` as built-in modules.

The [DOOM CLI example](examples/cli.dm) reads arguments, dispatches commands,
prints help, and reports bad usage with exit status 2. Its `upper` command
changes ASCII letters and leaves other UTF-8 bytes intact.

```sh
cargo build --locked --workspace
./target/debug/doom run examples/cli.dm -- --help
./target/debug/doom run examples/cli.dm -- echo "Hello, DOOM!"
./target/debug/doom run examples/cli.dm -- upper "Hello, DOOM!"
./target/debug/doom build examples/cli.dm --release -o target/doom-cli
./target/doom-cli upper "Hello, DOOM!"
```

The [file-summing CLI](examples/sum_file.dm) reads a file of signed
decimal integers and prints their sum. To compile it with the DOOM-written
compiler, build the compiler CLI from [`compiler/emit.dm`](compiler/emit.dm).
The Rust driver can turn its portable output into a native executable.

```sh
work_dir=$(mktemp -d)
./target/debug/doom build compiler/emit.dm --release -o "$work_dir/doomc"
"$work_dir/doomc" emit examples/sum_file.dm -o "$work_dir/sum.dvm" --std-dir std
./target/debug/doom build "$work_dir/sum.dvm" --release -o "$work_dir/sum"
printf '30\n-5\n17\n' > "$work_dir/numbers.txt"
"$work_dir/sum" "$work_dir/numbers.txt"
# 42
```

See the [bootstrap guide](compiler/README.md) to reproduce the compiler
itself and check where it differs from the Rust bootstrap.

## Editor tools

Configure an LSP client to launch `doom lsp` over standard input and output.
The server checks open `.dm` files and their relative imports using unsaved
editor contents when available. It publishes UTF-16 diagnostic ranges and
supports document formatting.

```sh
doom fmt examples/fibonacci.dm
doom fmt examples/fibonacci.dm --check
doom fmt examples/fibonacci.dm --write
```

The formatter aligns the indentation of lines that begin with code and adds
a final newline. It preserves comments, line endings, and inline spacing.
The default prints to stdout. Only `--write` replaces the file. See the
[editor tools ADR](docs/adr/0016-editor-tools.md) for scope and limits.

## Reuse emitted bytecode

```sh
./target/debug/doom emit --kind bytecode examples/fibonacci.dm -o fibonacci.dvm --cache-dir target/doom-cache
```

With `--cache-dir`, the Rust bootstrap resolves and parses the project and
looks for bytecode from the same compiler, target, source contents, and
resolved imports. A bytecode hit skips semantic analysis and lowering.
Unchanged files also reuse cached tokens across project edits. The output
must still be a new path. Unreadable or corrupt entries are rebuilt when
possible. Use a cache directory controlled by your build user. Deleting the
directory clears the cache.

The Rust bootstrap can lower independent checked functions on multiple CPU
workers. Small projects use serial lowering. Both modes preserve function
order and emit identical portable bytecode.

## Compile a native executable

```sh
./target/debug/doom build examples/fibonacci.dm -o target/fibonacci
./target/fibonacci
echo "$?"
```

The build produces a standalone host executable that returns 55. Ordinary
builds use Cranelift. `--release` selects Clang/LLVM at `-O3`. Use
`--backend cranelift --release` for optimized Cranelift or `--backend llvm`
to select LLVM explicitly. For LLVM executable builds, `--lto` enables
ThinLTO when the host linker supports it.

```sh
./target/debug/doom build examples/fibonacci.dm --release -o target/fibonacci-release
./target/debug/doom emit --kind llvm-ir examples/fibonacci.dm -o target/fibonacci.ll
```

Use `--object` to emit a relocatable object. Repeat `--link FILE` to supply
C objects or libraries for an executable. Set `CC` to select the linker driver
for Cranelift or `DOOM_CLANG` to select the Clang executable for LLVM. Builds
require a new output path. See the [LLVM ADR](docs/adr/0008-llvm-release.md)
and [native benchmark](benchmarks/README.md).

The native backends support macOS ARM64, Linux x86-64, and Linux ARM64. Build with
`cargo build --locked --workspace --no-default-features` for the frontend and
VM without native backends.

## Experimental GPU preprocessing

```sh
cargo build --locked --workspace --features gpu
./target/debug/doom check compiler/emit.dm --compiler-device gpu
```

With the optional feature enabled, `check`, native `build`, and
`emit --kind tokens` can use a GPU to classify whitespace and comment
delimiters. The CPU lexer still handles grammar and diagnostics. Ordinary
builds use the CPU by default. To try automatic calibration on this host,
set `DOOM_GPU_MIN_BYTES` to a positive source-size threshold and use
`--compiler-device auto`. The first eligible source is checked against the
CPU lexer, and GPU results must match and be faster before it is selected
for later sources. Automatic mode falls back to CPU if the device fails.
Forced GPU mode reports the failure. See the
[GPU benchmark](benchmarks/README.md#gpu-trivia-classification).

## Import functions from another file

```typescript
import { adjusted } from "./math.dm";

function main(): i32 {
    return adjusted(40);
}
```

In `math.dm`, declare the function with `export function adjusted(...)`.
Relative paths resolve from the importing file. A path without an extension
gets `.dm`. Check, VM run, bytecode emit, and native build all resolve the
same imports. The [module example](examples/modules/main.dm) returns 42.

Run `doom deps FILE.dm` to list direct and transitive import edges in
deterministic order. Each tab-separated row contains the quoted canonical
importer path, quoted source specifier, and either a quoted canonical target
path or `bundled`. This command resolves and parses imports. Use `doom check`
for semantic validation.

## Use local packages

Put a `doom.toml` in your application directory and another in its dependency
directory. Each manifest names an entry module relative to that directory.

```toml
[package]
name = "app"
entry = "main.dm"

[dependencies]
math = { path = "../math" }
```

If `../math` exports `answer` from its entry module, the application can use it
with `import { answer } from "pkg/math";`.

```sh
doom pkg lock
doom pkg check
doom pkg run
doom pkg emit -o app.dvm
doom pkg build --release -o app
```

A dependency can require a version on a fixed path or select from a local
directory of versioned packages.

```toml
[dependencies]
math = { versions = "../vendor/math", version = "^1.2" }
```

For example, `../vendor/math/1.2.0/doom.toml` declares
`version = "1.2.0"` in its `[package]` table. `doom pkg lock` selects the
highest matching local version. Builds and runs use the locked selection.
Regenerate and commit `doom.lock` after manifest changes or to select newly
available versions. Local source edits do not require a lock update.
See the [package ADR](docs/adr/0015-local-packages.md) for the full rules.

To compile the locked graph through the DOOM-written frontend, build the
compiler and export a package plan from the Rust driver. Run these commands
from the repository root with a package directory that has a current lockfile.

```sh
cargo build --locked --workspace
work_dir=$(mktemp -d)
./target/debug/doom build compiler/emit.dm --release -o "$work_dir/doomc"
./target/debug/doom pkg plan path/to/app -o "$work_dir/app.dpm"
"$work_dir/doomc" emit --package-plan "$work_dir/app.dpm" -o "$work_dir/app.dvm" --std-dir std
./target/debug/doom run "$work_dir/app.dvm"
```

The plan carries canonical paths, scoped aliases, and registry file lists.
Generate a fresh plan for each build that needs lock and registry validation.
See the [package-plan ADR](docs/adr/0020-locked-package-plans.md).

## Publish to a filesystem registry

Create a registry directory and set `DOOM_REGISTRY` to its path. To publish,
add a SemVer `version` to the package's `[package]` table, then run
`doom pkg publish DIRECTORY`. The directory argument defaults to the current
directory. The driver validates a staged copy and installs it at
`<registry>/<package>/<version>`. Publishing the same version twice fails.

Consumers declare a registry package by name and can choose their own alias.

```toml
[dependencies]
math = { registry = "doom-math", version = "^1.2" }
```

With the same registry configured, run `doom pkg lock` and import from
`pkg/math`. The lock pins the selected version and source checksum.
Use a registry directory managed by trusted publishers. Hosting and
authentication are outside the filesystem workflow.
See the [package ADR](docs/adr/0015-local-packages.md) for publication rules.

Build or publish through the DOOM-written frontend by passing
`--compiler ./doomc` to `doom pkg build` or `doom pkg publish`.
See [native package builds and publication](compiler/README.md#build-and-publish-packages-with-the-doom-frontend)
for the compiler build, registry configuration, and output options.

## Use the scalar C ABI

Declare foreign functions inside `extern "C" { ... }` and call them from an
`unsafe function`. Define a function that C can call with
`export extern "C" function`. Use matching C signatures for `i32` or
`c_int`, `i64`, and `void` returns.

```sh
./target/debug/doom build library.dm --object -o target/library.o
./target/debug/doom emit --kind c-header library.dm -o target/library.h
```

With the DOOM-written compiler, emit link IR and pass it to the native
driver for object and header generation.

```sh
work_dir=$(mktemp -d)
./target/debug/doom build compiler/emit.dm --release -o "$work_dir/doomc"
"$work_dir/doomc" emit --kind link-ir library.dm -o "$work_dir/library.dli"
./target/debug/doom emit --kind c-header "$work_dir/library.dli" -o "$work_dir/library.h"
./target/debug/doom build "$work_dir/library.dli" --object -o "$work_dir/library.o"
```

Link the object with a C compiler and include the generated header from C.
The [C round-trip fixture](bootstrap/rust/tests/fixtures/c_round_trip.dm)
shows imports and exports. The [native ADR](docs/adr/0004-native-host.md)
and [module ADR](docs/adr/0005-local-modules.md) record the current rules.

## M4 systems subset

```sh
./target/debug/doom run examples/struct_modules/main.dm
echo "$?"  # 42
./target/debug/doom run examples/slices.dm
echo "$?"  # 42
./target/debug/doomc emit --kind tokens examples/structs.dm
./target/debug/doom help build
```

Scalar-field structs can be copied, passed, returned, and exported from a
module. A const array supports a read-only local `[]i32` view with checked
indexing. The [file example](examples/file_io.dm) reads one byte from
`input.bin` and creates `output.bin` in the program's working directory.
`std/fs` handles move between const bindings and close automatically.
`std/ascii` supplies byte classifiers implemented in DOOM.

The [ownership ADR](docs/adr/0006-bootstrap-ownership.md) records the current
rules. Inside a `while` loop, `break;` exits the innermost loop and
`continue;` reevaluates its condition. Both close resources owned by scopes
they exit. The [compiler port](compiler/README.md) includes a DOOM-written token
scanner and a Rust/DOOM comparison test. The M5 port adds growable buffers,
call-scoped shared and exclusive buffer borrows, and runtime file paths.
The DOOM-written compiler rebuilds its own source into portable bytecode.
Successive generations produce identical compiler artifacts and compile the
same test programs. See the [reproducible bootstrap
instructions](compiler/README.md) for the build and comparison commands.
The DOOM-written compiler has its own `check`, `emit`, `--help`, and
`--version` commands. The Rust bootstrap provides the reference frontend,
native backends, and VM.


## Generics and SIMD

The Rust compiler specializes explicit generic calls for scalars and
copyable structs.

```typescript
function identity<T>(value: T): T {
    return value;
}

function main(): i32 {
    return identity<i32>(42);
}
```

The `std/simd` module supplies four-lane `i32x4` values with wrapping
addition, bitwise operations, and checked lane extraction. The
[SIMD example](examples/simd.dm) returns 42 on the VM and both native
backends. The DOOM-written compiler can also emit its bytecode.

Release builds apply [block-local SSA optimization](docs/adr/0009-block-local-ssa.md)
before native lowering. The [generics and SIMD ADR](docs/adr/0010-generics-and-simd.md)
records the supported subset and ABI.
