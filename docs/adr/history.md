# Earlier decisions

DOOM began in December 2026 as a compiler in Rust with a virtual machine. It was
replaced by a compiler written in DOOM, and most early decisions went with it.
This page keeps what they were about, since the numbers appear in old commits.
The full records are in the Git history:

```sh
git log --diff-filter=D --name-only -- docs/adr
```

## The compiler in Rust

[0028](0028-compiler-in-doom-with-a-c-seed.md) ended this part.

| Record | What it decided |
|---|---|
| 0001 | Start with a small compiler in Rust that keeps tokens and syntax in flat arrays |
| 0003 | Run programs as bytecode for a virtual machine with registers |
| 0004 | Create native programs with Cranelift |
| 0008 | Create release builds by writing C for Clang |
| 0009 | Fold constants and repeated expressions before either backend |
| 0010 | A first version of generic functions and of vectors with four integers |
| 0011 | Cache bytecode by the content of the sources. It turned out no faster than compiling again |
| 0012 | Compile functions on several threads |
| 0013 | Search for the end of comments with vector instructions |
| 0014 | Find whitespace and comments on the graphics card. [0043](0043-threads-instead-of-a-gpu.md) has the later measurements |
| 0016 | Build the formatter and the language server on the same parser |
| 0017 | Ship the standard library as source files |
| 0019 | Pass functions with C linkage between the two compilers |
| 0027 | Write C from the compiler in DOOM, which became the only backend |

## The first rules of the language

| Record | What it decided | Now |
|---|---|---|
| 0002 | Checked integers of 32 and 64 bits | [0030](0030-numbers-and-indexes.md) |
| 0005 | Imports by relative path, without circles | [the specification](../spec.md#modules-and-names) allows circles |
| 0006, 0007 | Ownership for files and byte buffers only | [0029](0029-ownership-with-inferred-lifetimes.md) |

## Files and packages

[0032](0032-packages-in-doom.md) replaced all of these.

| Record | What it decided |
|---|---|
| 0015 | Packages with a manifest, a lock file, and dependencies in local directories |
| 0018, 0026 | Report errors of files as numbers, for whole files and for streams |
| 0020 to 0025 | Move the handling of packages from Rust to DOOM step by step |

## Later ones

| Record | What it decided | Now |
|---|---|---|
| 0042 | A registry server that keeps its data in files, for people who run their own | [0051](0051-registry-with-accounts.md) |
| 0045 | No code for graphics cards in the first release, because a failed check could not stop the program there | [0055](0055-kernels.md) |
