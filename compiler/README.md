# DOOM compiler port

The first ported component is the [streaming scanner](frontend/lexer.dm).
The Rust bootstrap can compile it to a native executable or run it on the VM.
Run the scanner in a directory with a UTF-8 file named `source.dm` and an
unused `tokens.bin` path. It writes one byte per token category and returns
0 on success or 2 for supported lexical errors. A failed scan may leave its
partial token listing.

The scanner emits 0 for EOF, 1 for words, 2 for decimal integers, 3 for quoted
strings, ASCII values for single-character punctuation, and 128 through 134
for the supported pairs and recognized compound punctuation. It skips
whitespace and comments. The Rust comparison test runs the scanner on both
execution backends and covers example programs, the scanner's own source,
and malformed inputs.

```sh
cargo test --locked --workspace --test lexer_port
```

This port currently covers token boundaries and broad categories. Keyword
classification, numeric magnitude checks, UTF-8 validation, and source spans
still belong to the Rust lexer. The scanner uses fixed input and output names
while the language lacks runtime paths and general byte collections. A DOOM
parser, semantic checker, and code generator must be built and verified before
this port can compile another compiler generation.
