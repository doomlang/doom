# The DOOM compiler port

The compiler in this directory builds itself as portable DOOM bytecode and
generates C11 for executables and libraries. The Rust bootstrap supplies the reference
frontend, Cranelift and LLVM code generation, and the VM.

Build the compiler CLI from `compiler/emit.dm`. The `compiler/main.dm` and
`compiler/tree.dm` entry points are syntax utilities with two positional
arguments. Build the compiler to `target/doomc` or another unused output
path to keep the executable distinct from those utilities.

## Reproduce the bootstrap

From the repository root, build the bootstrap and use a fresh output directory.

```sh
cargo build --locked --workspace
boot_dir=$(mktemp -d)
./target/debug/doom build compiler/emit.dm --release -o "$boot_dir/doomc"
"$boot_dir/doomc" --help
"$boot_dir/doomc" emit compiler/emit.dm -o "$boot_dir/stage2.dvm" --std-dir std
./target/debug/doom run "$boot_dir/stage2.dvm" --fuel 800000000 -- \
    emit compiler/emit.dm -o "$boot_dir/stage3.dvm" --std-dir std
cmp "$boot_dir/stage2.dvm" "$boot_dir/stage3.dvm"
./target/debug/doom run "$boot_dir/stage3.dvm" -- \
    emit examples/fibonacci.dm -o "$boot_dir/fibonacci.dvm"
./target/debug/doom run "$boot_dir/fibonacci.dvm"
echo "$?"  # 55
```

The DOOM-written CLI supports `--help`, `--version`, `check INPUT`, and
`emit [--kind bytecode|link-ir|c-source] INPUT -o OUTPUT`. The `check` command validates
through bytecode lowering without writing an output file. Use
`--std-dir std` to locate source-level imports such as `std/num`.
For `check` and `emit`, options may appear before or after the input.
Use `--` before an input path beginning with a dash.
`--std-ascii FILE` and the earlier positional form `INPUT OUTPUT [STD_ASCII]`
resolve other source modules relative to the supplied ASCII file.
Use `doom emit --kind bytecode` to build stage 1
with the Rust bootstrap and run it with `doom run … --fuel 800000000` for
a VM-only bootstrap.

To run stage 3 as a native compiler and verify stage 4 directly:

```sh
./target/debug/doom build "$boot_dir/stage3.dvm" --release -o "$boot_dir/stage3"
"$boot_dir/stage3" emit compiler/emit.dm -o "$boot_dir/stage4.dvm" --std-dir std
cmp "$boot_dir/stage3.dvm" "$boot_dir/stage4.dvm"
```

The workspace self-host test checks byte-for-byte equality of stages 2 and
3 and includes the native stage 4 check on supported hosts. It also
compares exactly the C11 emitted by stages 2 and 3. The test compiles
fixtures for recursion, local imports, nominal structs, read-only
slices, buffer borrows, and source standard library modules. Compiler
regeneration in the VM uses the larger, explicit fuel budget above. The
default for other invocations stays at 10 million instructions.

The VM-only integration test builds stage 1 with a cold cache, a warm cache,
and a clean emit. It compares all three stage 1 artifacts before running the
cached compiler to reproduce stages 2 and 3.

## Supported compiler subset

The DOOM emitter resolves relative named imports and exports. It deduplicates
canonical paths, rejects import cycles, and collects function signatures
before lowering, so forward and recursive calls work. It checks `i32`,
`i64`, `bool`, `void`, scalar-field nominal structs, and the scoped buffer
borrows used by the bootstrap. It lowers blocks, guards, short-circuit
operators, loops with `break` and `continue`, and returns. It emits buffer
and file operations used by its own source, including DVM and DLI 23
recoverable streams. It also emits `std/simd` operations for copyable
`i32x4` values. It supports inferred local const `i32` arrays and
read-only local slice views with checked indexing. Explicit single-parameter
generic calls specialize copyable scalars and nominal structs. The compiler
caches instances across calls, including recursion and imported templates.
See the [generics ADR](../docs/adr/0010-generics-and-simd.md).

Use `doom build PROGRAM.dvm --release -o PROGRAM` to compile the resulting
bytecode with the Rust driver's native backend. Omit `--release` for the
default Cranelift backend.

The module loader parses directly into the shared syntax arena and rebases
spans for each imported file. The CLI can check library modules and emit portable bytecode without an entry
point. Executable programs use `function main(): i32`.

The DOOM-written CLI reports a diagnostic when project sources exceed its
1 MiB bootstrap buffer, including internal module separators. It reports
missing sources, imports, and output creation failures. Source encoding,
syntax, import, and function lowering diagnostics include the source path, one-based
line, and one-based byte column. Function lowering failures point to
the affected function's name. The emitter returns 2 for
syntax failures and 3 for I/O, resolution, checking, or lowering failures.

## Validate package metadata

```sh
"$boot_dir/doomc" validate-package path/to/app/doom.toml path/to/app/doom.lock
```

This checks the lock graph, root dependency version requirements, and the
root manifest checksum. To verify all manifest checksums, supply the
remaining manifests after the lockfile in lockfile order.

```sh
"$boot_dir/doomc" select-version '^1.2' 1.2.0 1.4.0 2.0.0
# 1.4.0
```

See the [metadata validation ADR](../docs/adr/0021-doom-package-validation.md)
for accepted TOML syntax and diagnostic behavior.

## Use the DOOM package CLI

```sh
"$boot_dir/doomc" pkg lock path/to/app
"$boot_dir/doomc" pkg verify path/to/app
"$boot_dir/doomc" pkg graph path/to/app
"$boot_dir/doomc" pkg check path/to/app --std-dir std
"$boot_dir/doomc" pkg emit path/to/app -o "$boot_dir/app.dvm" --std-dir std
```

Omit the directory to use the current one. Pass `--registry DIR` for
filesystem registry dependencies. `pkg emit` and `pkg check` use a plan
in memory. Use `pkg plan -o FILE.dpm` when you need the file, and
`pkg lock --replace` when you intend to update an existing lock.
The earlier `lock-package`, `plan-package`, and `validate-package`
commands remain available.

`pkg graph` verifies the lock and prints a JSON object with a `packages`
array. Package zero is the root. Each record contains canonical absolute
`root` and `entry` paths, an `imports` map from local alias to target array
index, and `registryFiles`, the verified file inventory for registry packages,
including their manifests. Local packages have an empty inventory. The report
takes its ordering from the compiler plan. It requires UTF-8 paths and must fit
in a 1 MiB buffer.
Scripts should check the command's exit status before parsing stdout.

## Build and publish packages with the DOOM frontend

```sh
./target/debug/doom pkg build path/to/app --compiler "$boot_dir/doomc" \
    --std-dir std --release -o "$boot_dir/app"

DOOM_REGISTRY=/path/to/local-registry ./target/debug/doom pkg publish path/to/app \
    --compiler "$boot_dir/doomc" --std-dir std
```

The build command uses the selected compiler to emit link IR. The driver
then verifies the artifact and invokes the native backend. Publication
uses the DOOM compiler to prepare and check the staged release. The
driver installs the entire release in one directory rename.
See the [native package and publication ADR](../docs/adr/0025-doom-native-packages-and-publication.md).

## Generate locks and verify registry releases

```sh
"$boot_dir/doomc" discover-version '^1.2' path/to/version-directory
"$boot_dir/doomc" lock-package path/to/app path/to/app/doom.lock
"$boot_dir/doomc" lock-package path/to/app path/to/app/doom.lock path/to/registry
"$boot_dir/doomc" verify-registry path/to/registry/pkg/1.2.0 EXPECTED_SHA256
```

Use a fresh output path for either lock command. Pass a registry directory
when the graph uses registry dependencies. The standalone verifier takes
the expected `release_sha256` from the lockfile. See the [lock generation
ADR](../docs/adr/0022-doom-lock-generation.md) for limits.

## Use locked packages

Either compiler can export a host-specific package plan for a locked
project. The DOOM writer validates its manifest subset, preserves pinned
versions, and recomputes registry and manifest checksums. The DOOM
module loader resolves `pkg/ALIAS` within the importing package and checks that relative
imports remain in that package. Registry imports are restricted to the
plan's file lists. Generate a fresh plan for each build that needs to
verify registry content and manifest changes.

```sh
"$boot_dir/doomc" plan-package path/to/app "$boot_dir/app.dpm"
"$boot_dir/doomc" check --package-plan "$boot_dir/app.dpm" --std-dir std
"$boot_dir/doomc" emit --package-plan "$boot_dir/app.dpm" -o "$boot_dir/app.dvm" --std-dir std
```

Append the registry directory as the last argument to `plan-package`
when the graph uses registry dependencies. The output path must be fresh.
See the [streaming and package plan ADR](../docs/adr/0023-streaming-checksums-and-package-plans.md).

Both compilers can use the [standard library](../std/README.md). The
DOOM compiler also accepts `--kind link-ir` with `--package-plan` for
packages with C imports or exports.

## Build through the DOOM C11 emitter

```sh
"$boot_dir/doomc" emit --kind c-source examples/fibonacci.dm -o target/fibonacci.c
cc -std=c11 -O2 target/fibonacci.c -o target/fibonacci
```

The example exits with status 55. The same `--kind c-source` option works
with `pkg emit` for locked packages. The emitter supports scalar C imports
and exports. Add C sources or objects to the linker invocation when the
program imports external functions. An emitted library can be linked with
a C caller.

Programs using buffers, files, or command-line arguments link the shared
runtime. To build the compiler through C11 using an existing DOOM seed,
run this from the repository root.

```sh
./tools/bootstrap-c11.sh ./doomc target/verified-c11
```

The script takes a seed with `emit --kind c-source` support and creates a
fresh directory. It links the compiler and shared runtime using `CC`
(default `cc`), then verifies that the new compiler reproduces the same C
translation unit. You can also use a seed DVM with a VM runner built
without native backend support.

```sh
cargo build --locked --release --no-default-features --bin doom --target-dir target/vm-bootstrap
./tools/bootstrap-c11.sh --vm ./target/vm-bootstrap/release/doom ./seed.dvm target/verified-vm-c11
```

Use a portable artifact from a DOOM compiler with `emit --kind c-source`
support as `seed.dvm`. In VM mode `DOOM_BOOTSTRAP_FUEL` overrides the default instruction budget
of 2 billion. Both commands emit `doomc.dvm` and take an optional final
reference DVM argument. When supplied, the script requires identical
bytecode before naming the executable `doomc`. Linux builds link libcrypto
for the compiler's checksum operations. The self-host test passes bytecode
from the VM generation as the reference and uses a portable seed when
the Rust native backends are disabled.
See the [C11 emitter ADR](../docs/adr/0027-doom-c11-backend.md) for
linkage and size limits.

## Link C imports and exports

The DOOM-written frontend checks fixed scalar C signatures and requires
an `unsafe function` body to call a C import. Emit link IR to preserve
C ABI tags, then use the Rust native driver to build an object or link an
executable. Use `--link bridge.o` when the executable needs a user-supplied
C object. The normal VM accepts portable DVM artifacts.

```sh
"$boot_dir/doomc" emit --kind link-ir library.dm -o "$boot_dir/library.dli"
./target/debug/doom emit --kind c-header "$boot_dir/library.dli" -o "$boot_dir/library.h"
./target/debug/doom build "$boot_dir/library.dli" --object -o "$boot_dir/library.o"
```

See the [link IR ADR](../docs/adr/0019-native-link-ir.md) for the artifact
format and the [native ADR](../docs/adr/0004-native-host.md) for ABI limits.

## Inspect syntax

The DOOM-written compiler can emit `compiler/tree.dm` as portable bytecode.
The parser tests compare its tree output with the Rust-built utility.

```sh
./target/debug/doom run compiler/main.dm -- examples/fibonacci.dm target/parse-report
./target/debug/doom run compiler/tree.dm -- examples/fibonacci.dm target/fibonacci.dast
```

The syntax checker writes a signed little-endian i32. Success writes the end
offset and exits 0. Failure writes `-(error_offset + 1)` and exits 2. Both
inspection tools exit 3 on syntax arena exhaustion without generating an
output file.

A successful tree starts with DAST and a little-endian u32 version number of 1.
Each postorder record then contains `kind, start, end, child_count` as four
little-endian u32 words. The module root is last. Source spans are byte
ranges, and names and literals refer to the original source.
