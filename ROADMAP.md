# DOOM roadmap

The milestones come from the
[specification](DOOM_LANGUAGE_SPEC.md#14-roadmap-and-acceptance-gates).
A milestone is done when its exit criteria are covered by tests that run.
[STATUS.md](STATUS.md) has the details and test results.

| Milestone | State | |
|---|---|---|
| M0 Specification | done | grammar subset, numeric rules, decision records |
| M1 Frontend | done | lexer, parser, types, errors with locations |
| M2 Execution without a native backend | changed | the bytecode VM gave way to an interpreter for compile-time code |
| M3 Native code and C | done | executables, libraries, calls in both directions, headers |
| M4 Systems programming and library | done | ownership, collections, files, processes, network, arenas |
| M5 Self-hosting | done | the compiler is written in DOOM only and reproduces itself |
| M6 Optimized native code | done | optimization by Clang or GCC, generics, SIMD |
| M7 Parallel and incremental builds | mostly | parallel C compilation and an object cache. Checking runs on one thread and starts over every time |
| M8 GPU compiler research | stopped | measured in the Rust bootstrap, not carried over |
| M9 Ecosystem | done | packages, language server, formatter, warnings, documentation, debuggers |
| M10 Long term | partly | async functions, reflection, WebAssembly, and freestanding programs are done. GPU kernels are not |

## Before a first release

These need a decision by the maintainer:

- a license, and whether the name can be used
- the oldest Linux distribution that binaries should support
- pushing the repository, so that the workflows in `.github` run for the first
  time

## Next

- Encrypted connections for `std/http`
- Checking modules in parallel, and keeping results between runs
- A hosted package registry
- Global variables of C libraries in imported headers

## Later

- GPU kernels: address spaces, dispatch, and the memory model are open
  questions in the specification
- `f16` numbers
- Independent review of the borrow checker and of `unsafe` code in `std`
- Generic parameters that are numbers
