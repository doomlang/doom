# Compiler components written in DOOM

Build the Rust bootstrap with `cargo build --locked --workspace`. Each
component below is a DOOM program that can run in the VM or compile to a
native executable with the bootstrap.

## Parse source and inspect syntax

```sh
./target/debug/doom run compiler/main.dm -- examples/fibonacci.dm target/parse-report
./target/debug/doom run compiler/tree.dm -- examples/fibonacci.dm target/fibonacci.dast
```

The syntax checker writes a signed little-endian i32 to the report. Success
writes the end offset and exits 0. Failure writes `-(error_offset + 1)` and
exits 2. The tree driver writes an artifact only for a successful parse. It
begins with the four bytes DAST followed by a little-endian u32 version number
of 1. Each postorder record then contains four little-endian u32 words
`kind, start, end, child_count`. The last record is the module root. A
consumer can reconstruct the tree by reducing each record over its immediate
child subtrees. Source spans are byte ranges. Names and literals refer to
the original source.

The buffered lexer validates UTF-8, recognizes keywords, and checks decimal
literal magnitudes. The parser uses recursive descent and Pratt precedence.
It returns the first error and has explicit nesting and arena limits. The
older [streaming scanner](frontend/lexer.dm) remains an independent token
boundary fixture. Rust tests compare syntax outcomes and error locations
on a shared corpus, including the DOOM parser's own source.

## Compile a program with the DOOM-written compiler

```sh
./target/debug/doom build compiler/emit.dm -o target/doom-from-doom
printf 'function main(): i32 { let n = 40; return n + 2; }\n' > target/subset.dm
./target/doom-from-doom target/subset.dm target/subset.dvm
./target/debug/doom run target/subset.dvm
echo "$?"  # 42
```

Use new output filenames for the report, syntax tree, compiler executable,
and bytecode. The emitter supports a single `function main(): i32` with
checked i32 arithmetic, local let and const bindings, assignment, and a final
return. It folds constant-only returns and emits checked arithmetic
instructions for programs with locals. Syntax errors exit 2. Unsupported
programs and invalid constant-only expressions exit 3 without creating
bytecode. Tests build the emitter as both bytecode and a native executable,
compare their artifacts, and run those artifacts against the Rust compiler's
reference results.

Successive compiler generations remain pending. The DOOM emitter still needs
module and function resolution, general typing, control-flow lowering, and
more backend coverage before it can compile its own source.
