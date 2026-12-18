# Register bytecode for the bootstrap

Use the typed register IR as the decoded bytecode representation. A function
contains a register type table, parameter prefix, instructions and source byte
ranges. Instructions define explicit forward branches and returns. The verifier
checks register bounds, operand types, call signatures, forward jump targets,
definite initialization at joins, and termination of reachable paths. The
bootstrap subset needs no back edges. Ownership MIR and SSA are deferred until
their consumers arrive.

Wire version 1 starts with the four bytes DVM followed by NUL, then the
little-endian u32 version number. Next comes a u32 function count. Each function
contains a u32 name length, UTF-8 identifier, u32 parameter count, u8 return
type, u32 register count followed by the u8 register types, and u32 instruction
count. Types 0 through 3 are void, bool, i32, and i64. Each instruction begins
with a u32 source start and exclusive end byte offset, then a u8 opcode.

Register indices, function indices, jump targets, and argument counts are u32.
The all-ones index represents an absent register where explicitly allowed.
Booleans are u8 values zero or one, and signed constants use little-endian
two's-complement encoding. Operator tags are assigned in order to addition,
subtraction or unary negation, multiplication, division, remainder, logical
negation, equality, inequality, less-than, less-than-or-equal, greater-than,
and greater-than-or-equal. All tags start at zero.

| Opcode | Operands in wire order |
|---|---|
| 0 | Destination register, type tag, typed literal |
| 1 | Destination register, source register |
| 2 | Operator tag, destination register, source register |
| 3 | Operator tag, destination register, left register, right register |
| 4 | Destination register, source register |
| 5 | Optional destination register, callee index, argument count, argument registers |
| 6 | Branch polarity, test register, target instruction |
| 7 | Target instruction |
| 8 | Optional return register |

Reject unknown versions, trailing data and malformed instructions. The bootstrap
reader has a 32 MiB artifact limit. Verification bounds branch-state work at
16 million register entries per function. Execution limits the call stack to
256 frames, live frame storage to one million registers, and fuel to ten
million units. Each executed instruction and each register allocated in a
frame costs one fuel unit. Source is limited to 1 MiB and syntax nesting is
bounded.

Version 1 is provisional. The model stores single-file source offsets. A later
source map can preserve file metadata without embedding host filesystem paths.
No artifact compatibility promise has been adopted.

Version 2 keeps this instruction set and adds a u32 entry function index after
the version word. The all-ones value represents a unit without an entry point.
Each instruction now carries a u32 source file ID before its start and end
offsets. Function names are labels and can repeat when multiple modules define
the same spelling. Call targets remain function indices. The reader still
accepts version 1 and derives its entry from the unique function named main.

Version 3 adds opcode 9 for indexed scalar storage. Its four u32 operands
are destination, base register, element count and index register. The verifier
checks the entire register range. Execution checks each index. Structured
loops use backward unconditional jumps whose incoming register state must
satisfy the header's initialization requirements.

Version 4 adds the File register type with tag 4 and opcodes 10 through 14.
Opcode 10 encodes a mode byte (read or create-new write), destination register,
path byte count and UTF-8 path. Move, read, and write each encode two register
indices. Close encodes one. File registers participate in linear ownership
verification and are unavailable to ordinary copy, argument and return
operands.

Version 5 replaces the function's scalar result tag with a u32 result count
and that many scalar type tags. Zero represents void. Call and return operands
keep their existing encoding. Their optional register now names the start of
a contiguous result range. The reader continues to accept versions 1 to 4.

Versions 6 through 10 add these bootstrap operations:

| Version | New type tags | New opcodes and operands |
|---|---|---|
| 6 | 5 owned byte buffer | 15 new buffer (dest), 16 append byte (buffer, source), 17 read byte (dest, buffer, index), 18 length (dest, buffer) |
| 7 | — | 19 argument (dest, index), 20 runtime path open (mode byte, dest, buffer) |
| 8 | 6 shared buffer parameter | Existing call opcode accepts readable buffer arguments for this parameter type |
| 9 | 7 exclusive buffer parameter | Existing call opcode accepts writable buffer arguments and rejects aliases across an exclusive argument |
| 10 | — | 21 append i32 little-endian (buffer, source), 22 read byte or EOF (dest, buffer, index) |

Owned buffers use the same move and drop opcodes as files. All register
operands are u32 indices. Borrowed buffer types appear in parameter registers
only. A file path open uses the same mode byte as the literal form. The v10
reader continues to accept v1–v9.

Version 11 adds opcode 23 for in-place little-endian word replacement
(buffer, offset, source) and opcode 24 for truncation (buffer, length).
Version 12 adds opcode 25 for canonicalizing a runtime path into a fresh
owned buffer (destination, source). The reader continues to accept earlier
versions. The VM's default fuel budget is unchanged. The run command accepts
an explicit `--fuel COUNT` for larger workloads such as compiler regeneration.
