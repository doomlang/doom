# DOOM standard library

This directory holds standard-library modules written in DOOM. The bootstrap
also exposes built-in modules implemented by the compiler and execution
backends. Import either kind using its `std/...` name.

| Module | Operations | Implementation |
|---|---|---|
| `std/ascii` | `isSpace`, `isDigit`, `isIdentifierStart`, `isIdentifierContinue` | [DOOM source](ascii.dm) |
| `std/buffer` | Compare, search, and append byte ranges or repeated bytes | [DOOM source](buffer.dm) |
| `std/text` | ASCII case conversion, trimming, and delimiter-separated field ranges | [DOOM source](text.dm) |
| `std/num` | Checked signed decimal parsing and formatting for `i32` and `i64` | [DOOM source](num.dm) |
| `std/path` | POSIX basename and extension ranges, validated component appends | [DOOM source](path.dm) |
| `std/files` | Bounded reads, exclusive and atomic writes, and checked directory listing and creation | [DOOM source](files.dm) |
| `std/i32vec` | Push, pop, index, update, and swap signed integers in a growable buffer | [DOOM source](i32vec.dm) |
| `std/hex` | Encode and decode binary buffers as ASCII hex | [DOOM source](hex.dm) |
| `std/utf8` | Validate UTF-8 and decode or append Unicode scalar values | [DOOM source](utf8.dm) |
| `std/csv` | Read and append comma-separated fields, including multiline quoted values | [DOOM source](csv.dm) |
| `std/binary` | Checked reads and appends of unsigned 16-bit and 32-bit words in either byte order | [DOOM source](binary.dm) |
| `std/semver` | Validate, match, and order semantic versions | [DOOM source](semver.dm) |
| `std/checksum` | Hash buffers, files, or ordered byte and file parts with SHA-256 | [DOOM source](checksum.dm) |
| `std/json` | Encode and decode JSON string tokens using UTF-8 byte buffers | [DOOM source](json.dm) |
| `std/toml` | Scan and decode basic and literal TOML strings | [DOOM source](toml.dm) |
| `std/bytes` | Program arguments and owned, growable byte buffers | Compiler intrinsics with [native buffer support](../runtime/bytes.c) |
| `std/fs` | `openRead`, `openWrite`, `readByte`, `writeByte`, `canonicalPath`, `tryReadFile`, `tryWriteFile`, `tryCanonicalPath` | Compiler intrinsics for owned file handles and paths |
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

## Working with the source modules

- `ByteBuffer` holds up to 1 MiB. Range helpers use half-open byte offsets.
  The text helpers change ASCII letters and preserve other bytes.
- The decimal parsers accept an optional sign followed by one or more
  digits. Trim surrounding whitespace separately. Check the returned
  `ok` field before reading the parsed value.
- Use `readFile(path, limit, output)` for a recoverable bounded read. It
  reports a status and the number of appended bytes. On failure it leaves
  the output unchanged. `writeFileNew(path, input)` returns a status and
  requires a fresh path. A write failure after creation can leave a partial
  file. The older `readBounded` and `writeNew` helpers trap on I/O errors.
  See the [status codes and I/O contract](../docs/adr/0018-recoverable-file-operations.md).
- Hex encoding emits lowercase digits. Decoding accepts either case and
  preserves the destination buffer on malformed input.
- Use `nextScalar` to walk UTF-8 by byte offset. Stop at the buffer length.
  A malformed sequence returns `valid: false` and leaves the offset unchanged.
  `appendScalar` accepts Unicode scalar values and preserves the buffer on failure.
- CSV accepts LF and CRLF record boundaries and doubles embedded quotes.
  `readCsvField` appends the decoded bytes and returns the offset of the next
  field. Status 1 reports malformed input and status 2 reports insufficient
  space. Both preserve the destination. A comma followed by end of input
  starts a final empty field. Treat a zero-length file as zero records if
  the application distinguishes empty files from empty fields.
- Use `appendJsonString(input, start, end, output)` to escape and quote a
  half-open UTF-8 byte range. It returns false for invalid input or
  insufficient space. Use `readJsonString` to append the decoded bytes
  of one quoted token within the supplied range. Status 0 returns the
  byte offset after the closing quote. Status 1 locates malformed input,
  including unpaired surrogate escapes. Status 2 indicates insufficient
  space. Both operations preserve the destination on failure. The codec
  operates on string tokens. Object, array, and number parsing remain open.
- Start an integer vector with an empty `ByteBuffer`. Initialize and mutate
  it through `std/i32vec`, which stores signed `i32` values in little-endian
  order and checks indices and element alignment.

The [file-summing CLI](../examples/sum_file.dm) combines arguments, bounded
file reads, trimming, checked decimal parsing, and output. Run it from the
repository root after building the workspace.

```sh
input_dir=$(mktemp -d)
printf '30\n-5\n17\n' > "$input_dir/numbers.txt"
./target/debug/doom run examples/sum_file.dm -- "$input_dir/numbers.txt"
# 42
```


Use `appendFileSha256Hex(path, output)` for a regular file up to 16 MiB.
Use `appendChecksumBytes` and `appendChecksumFile` to describe an ordered
stream, then `appendStreamSha256Hex` to hash it. The stream keeps file
contents out of the byte buffer and preserves the output on failure.
