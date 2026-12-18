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
