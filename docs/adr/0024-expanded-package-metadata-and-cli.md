# 0024 Expand DOOM package metadata and group package commands

The DOOM manifest reader supports dotted package keys, inline dependency
tables, dependency subtables, and dotted dependency fields. Quoted keys
can use single-line TOML basic and literal strings. Values also support
multiline basic and literal strings, Unicode escapes, CRLF normalization,
and basic-string line continuation. Schema checking uses decoded bytes.
Checksums still cover the exact manifest bytes on disk. Lockfile handling
continues to use the Rust-compatible version 1 representation.

The package parser still accepts only fields declared by the package schema.
The standard library exposes TOML string scanning and decoding. It has no
general-purpose TOML document representation.

`doomc pkg lock` defaults to writing a new `doom.lock` in the package
directory. Use `--replace` to replace it atomically after successful graph
resolution, or `-o` to select another destination. `pkg plan` writes a DPM
artifact. `pkg verify` validates the locked graph and checksums, and
`pkg check` and `pkg emit` compile from an in-memory plan. The grouped
commands default to the current directory and accept an explicit
`--registry DIR`. Source checking and emission accept `--std-dir DIR`.
`pkg emit --kind link-ir` preserves scalar C linkage.

The atomic writer stages data in the destination directory and renames
it after all writes succeed. It cleans up a staged file if publication
fails. It makes no durability guarantee. DVM version 21 adds the
recoverable replacement operation used by `std/files.writeFileAtomic`.
