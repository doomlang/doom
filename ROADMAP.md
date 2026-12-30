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
| M7 Parallel and incremental builds | mostly | every phase except type checking uses all cores, and finished objects are reused. Checking starts over every time |
| M8 GPU compiler research | done | measured, and slower than threads for realistic projects, see [0043](docs/adr/0043-threads-instead-of-a-gpu.md) |
| M9 Ecosystem | done | packages, language server, formatter, warnings, documentation, debuggers, a registry server, and tools for AI agents |
| M10 Long term | partly | async functions, reflection, WebAssembly, and freestanding programs are done. GPU kernels are [postponed](docs/adr/0045-no-gpu-kernels-yet.md) |

## Before a first release

- Push the repository, so that the workflows in `.github` run for the first
  time
- Run the tests on Windows itself
- Choose an address for the public registry and host it, see
  [packages](docs/packages.md)

## Next

- Check types on several threads
- Keep the results of checking between runs
- Encrypted connections on Windows
- Global variables of C libraries in imported headers

## Later

- GPU kernels, which need a design of their own first
- `f16` numbers
- Independent review of the borrow checker and of `unsafe` code in `std`
- Generic parameters that are numbers
