# Changelog

What changed in DOOM, for people who use it. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

Until version 1.0, a new minor version such as 0.4 can break programs, and a patch
version such as 0.3.1 does not. Releases of the standard library as a package are
listed as `std`.

## Unreleased

This will be 0.3.0, the first release.

### The language

- Syntax close to TypeScript, with structs, enums, interfaces, generics, closures,
  and pattern matching
- Ownership and borrowing without written lifetimes
- Checked arithmetic, casts, and indexes in every build
- Errors as values with `Result` and `?`, and `T | null` instead of null pointers
- Threads without data races, async functions, vectors of numbers, and kernels
  that run on graphics cards
- Code that runs while compiling, and generated methods for comparing, printing,
  hashing, and JSON
- C headers as imports, and libraries for C programs

### The standard library

- Text, regular expressions, collections, and big integers
- Files, processes, sockets, TLS, HTTP/1.1, HTTP/2, and WebSockets
- JSON, TOML, CSV, compression, hashing, and encryption
- Threads, channels, and an executor for async functions
- Dates, time zones, random numbers, logging, and command line arguments

### Tools

- `doom` builds, runs, tests, measures, formats, and documents programs, and fixes
  common mistakes
- Packages from [doompkg.org](https://doompkg.org), Git, and local directories, with
  a lock file
- `doom login` in the browser, and publishing from GitHub Actions and GitLab CI
  without a stored password
- The standard library as the package `std`, for fixes between two releases of the
  compiler
- `doom = "^0.3"` in `doom.toml` for the compilers that a package works with
- A language server, support for gdb and lldb, and an extension for VS Code
- `doom eval`, output as JSON, and `doom mcp` for AI agents

### Systems

- Linux and macOS on x86-64 and ARM64, Windows on x86-64, WebAssembly with WASI,
  and programs without an operating system
