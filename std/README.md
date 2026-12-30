# DOOM standard library

This directory holds standard-library modules written in DOOM. The bootstrap
also exposes built-in modules implemented by the compiler and execution
backends. Import either kind using its `std/...` name.

| Module | Operations | Implementation |
|---|---|---|
| `std/ascii` | `isSpace`, `isDigit`, `isIdentifierStart`, `isIdentifierContinue` | [DOOM source](ascii.dm) |
| `std/buffer` | Compare, search, and append byte ranges or repeated bytes | [DOOM source](buffer.dm) |
| `std/text` | ASCII case conversion, trimming, delimiter-separated field ranges, and byte offsets to line positions | [DOOM source](text.dm) |
| `std/num` | Checked signed decimal parsing and formatting for `i32` and `i64` | [DOOM source](num.dm) |
| `std/path` | POSIX basename, parent, extension, and directory-prefix positions, validated component appends | [DOOM source](path.dm) |
| `std/files` | Bounded reads, streaming copies, exclusive and atomic writes, and checked directory listing and creation | [DOOM source](files.dm) |
| `std/i32vec` | Push, pop, index, update, and swap signed integers in a growable buffer | [DOOM source](i32vec.dm) |
| `std/hex` | Encode and decode binary buffers as ASCII hex | [DOOM source](hex.dm) |
| `std/base64` | Encode and decode canonical padded base64 | [DOOM source](base64.dm) |
| `std/uri` | Encode and decode percent escapes for URI components | [DOOM source](uri.dm) |
| `std/utf8` | Validate UTF-8, locate malformed sequences, and decode or append Unicode scalar values | [DOOM source](utf8.dm) |
| `std/csv` | Read and append comma-separated fields, including multiline quoted values | [DOOM source](csv.dm) |
| `std/binary` | Checked reads and appends of unsigned 16-bit and 32-bit words and signed 16-bit, 32-bit, and 64-bit words in either byte order | [DOOM source](binary.dm) |
| `std/varint` | Canonical signed and unsigned LEB128 reads and appends | [DOOM source](varint.dm) |
| `std/semver` | Validate, match, and order semantic versions | [DOOM source](semver.dm) |
| `std/checksum` | Hash buffers, files, or ordered byte and file parts with SHA-256 | [DOOM source](checksum.dm) |
| `std/json` | Parse JSON documents and encode or decode UTF-8 string tokens | [DOOM source](json.dm) |
| `std/toml` | Scan and decode basic and literal TOML strings | [DOOM source](toml.dm) |
| `std/bytes` | Program arguments and owned, growable byte buffers | Compiler intrinsics with [native buffer support](../runtime/bytes.c) |
| `std/fs` | `openRead`, `openWrite`, `readByte`, `writeByte`, `canonicalPath`, `tryReadFile`, `tryWriteFile`, `tryCanonicalPath`, recoverable streams | Compiler intrinsics for owned file handles and paths |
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

`appendLiteral(output, "text")` appends the UTF-8 bytes of a literal to
a writable byte buffer. It accepts literals up to 4096 bytes and returns
false without changing the buffer if allocation fails or the text would
exceed its capacity. Literal appends use bytecode version 24.

`printBytes` is available in bytecode version 15. Use a current bootstrap
to run artifacts that contain it. The current VM continues to read older
supported bytecode versions.

`std/files.copyFileNew(source, destination, chunkSize)` opens the source
and creates a new destination exclusively. It accepts chunk sizes from
1 byte through 1 MiB and can copy files larger than a single byte buffer.
It returns `FileCopy` with a portable status and an `i64` count of bytes
written. A transfer failure may leave that prefix at the destination.

`std/varint` supports the full `i64` range for signed LEB128 and the
nonnegative `i64` range for unsigned LEB128. Reads return the next offset
on success and the original offset for truncated, out-of-range, or
noncanonical encodings. An append that would exceed buffer capacity
leaves the destination unchanged.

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
- For larger files, open an owned stream with `tryOpenRead` or
  `tryOpenWrite`, then check `streamStatus`. Use `tryReadChunk` to append
  bytes and `tryWriteChunk` to write a byte range. These operations return
  byte counts or negative statuses. A zero read means EOF. A short write
  advances by the returned count. Handles close on scope exit. See the
  [streaming contract](../docs/adr/0026-recoverable-file-streams.md).
- Hex encoding emits lowercase digits. Decoding accepts either case and
  preserves the destination buffer on malformed input.
- `std/base64` uses the standard alphabet and emits padding. Decoding
  requires canonical padding and pad bits and rejects whitespace. Both
  operations preserve the destination and return false for malformed input
  or insufficient buffer space.
- `std/uri` works on bytes. Encoding escapes everything outside the URI
  unreserved set. Decoding consumes percent escapes once and preserves
  literal plus signs. Malformed escapes or insufficient buffer space
  leave the destination unchanged.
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
  space. Both operations preserve the destination on failure.
- Use `parseJson(input, start, end, tree)` to parse a complete JSON document.
  Query the preorder tree with `jsonNodeAt(tree, index)`. Record kinds 1
  through 7 represent object, array, string, number, true, false, and null.
  An out-of-range index returns kind 0. Each record has a half-open source
  span and a `next` index past its subtree. Object children alternate key
  strings and values, preserving duplicate keys and input order. Number
  spans retain the exact decimal spelling. String spans include the quotes
  and can be passed to `readJsonString` for decoding.
- Start a JSON tree with an empty buffer. Further parses append at the next
  record index. A successful parse returns status 0 and the end offset.
  Errors return the byte offset and status 1 for invalid input, 2 for a full
  tree, or 3 for more than 64 nested containers. The tree is preserved on
  failure. Each node uses 16 bytes, including object keys.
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
