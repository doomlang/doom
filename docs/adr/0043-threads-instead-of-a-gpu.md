# 0043 Compile with threads instead of a GPU

## Decision

The compiler uses all processor cores for large programs: files are read and
lexed, functions are checked for ownership, C code is written, and warnings
are searched at the same time. The output does not depend on the number of
threads. The compiler does not use a GPU.

## Measurements

A generated project of 252,000 lines (7.7 MB) on an Apple M5, release build:

| `doom check` | before | after |
| --- | --- | --- |
| whole command | 615 ms | 187 ms |
| read and parse | 55 ms | 26 ms |
| check borrows | 104 ms | 24 ms |
| generate C | 168 ms | 45 ms |

Lexing is the step that suits a GPU best, because every byte can be looked at
independently. A Metal prototype did only its first part, finding where tokens
begin:

| source | lexer with threads, complete | open the GPU | first part on the GPU |
| --- | --- | --- | --- |
| 7.7 MB | 6 to 8 ms | 25 to 32 ms, 103 ms the first time | 1.2 ms |
| 77 MB | 55 to 59 ms | 28 ms | 4 to 9 ms |

Tokens and names would still have to be collected on the processor. A GPU
would therefore make every project below about two million lines slower and
could save a few milliseconds of seconds above that. Later phases follow
pointers and branch all the time, which GPUs are bad at, and Clang, which
takes most of a clean build, does not run on a GPU at all.

## Consequences

There is no driver, no second implementation of the lexer, and no difference
between machines with and without a GPU. The measurement should be repeated
if the compiler ever gets a backend of its own whose work is one large batch.
