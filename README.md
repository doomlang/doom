# DOOM

DOOM (Data-Oriented Optimizing Machine) is an independent systems programming
language project. See [the language specification](DOOM_LANGUAGE_SPEC.md) and
[implementation status](STATUS.md).

## Build and test

Install stable Rust with Cargo, rustfmt, and Clippy.

```sh
cargo build --locked --workspace
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
```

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

The bootstrap subset supports single-file functions, recursion, local
`let` and `const` bindings, assignments, `if/else`, and returns. Its types
are `i32`, `i64`, `bool`, and return-only `void`. Integer arithmetic and
narrowing casts trap on overflow. Loops, imports, strings, ownership, native
builds, and C interoperability are future work. See the [integer
ADR](docs/adr/0002-bootstrap-integers.md) and [bytecode
ADR](docs/adr/0003-register-bytecode.md) for precise bootstrap rules.
