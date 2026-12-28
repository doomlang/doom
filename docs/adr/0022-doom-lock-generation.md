# 0022 Generate package locks and verify registry releases in DOOM

`doomc discover-version REQUIREMENT DIRECTORY` enumerates immediate
directories and selects the highest matching SemVer. It ignores regular
files and symlinks and limits an index to 1,024 entries. Directory
enumeration is a host operation. The VM uses Rust filesystem services and
native executables use POSIX directory APIs. DVM version 19 carries this
operation. `std/files` exposes the operation and a checked reader for its
directory records.

`doomc lock-package DIRECTORY OUTPUT [REGISTRY]` reads the root manifest
and resolves its path, version-directory, and filesystem-registry
dependencies in DOOM. The grouped `doomc pkg lock` command also supports
atomic replacement through `--replace`. An explicitly supplied registry path enables
registry dependencies. The resolver canonicalizes package roots, sorts
aliases, validates selected manifest versions, detects cycles, and
deduplicates packages. It emits version 1 lockfiles with the same field
and traversal order as the Rust driver. The output path must be fresh.
Lock generation observes the DOOM metadata parser's TOML subset and
does not inspect source-level imports. The Rust package commands
continue to support the full existing TOML and source-validation workflow.

`doomc verify-registry DIRECTORY SHA256` walks the release and checks the
registry fingerprint against a supplied lockfile digest. It hashes the
registry domain prefix and component-sorted path and content records
with little-endian lengths. It rejects symlinks in the scanned release
and ignores hidden entries and `target`. The verifier takes an expected
digest explicitly. See the [streaming and package plan ADR](0023-streaming-checksums-and-package-plans.md)
for checksum limits and locked plan generation.
