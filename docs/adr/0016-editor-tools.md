# 0016 Reuse the bootstrap frontend for editor tools

`doom fmt` parses the supported grammar and uses token spans to align
leading indentation on lines beginning with code. It preserves inline
spacing and comment bytes. The CLI writes to stdout by default, checks
without writing in `--check` mode, and replaces the file atomically in
`--write` mode. Syntactically invalid inputs are left intact.

`doom lsp` serves JSON-RPC 2.0 over stdio with bounded messages. It supports
full-document updates, compiler diagnostics, and formatting for open local
`.dm` files. The project loader reads open document overlays before disk,
so editing an imported file updates diagnostics in files that import it.
Positions use UTF-16 code units. An error in a dependency can also appear on
its importing document with the original source location in the message.

The server checks open documents synchronously after an edit and currently
supports up to 32 open documents. Package-aware analysis, completion,
navigation, and incremental document edits remain future work. The DOOM
syntax-tree utility can now be bootstrapped by the DOOM-written compiler.
The formatter and language server currently live in the Rust driver.

[Language Server Protocol 3.17](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/)
