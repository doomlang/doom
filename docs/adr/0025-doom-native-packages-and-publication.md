# 0025 Use the DOOM frontend for native package builds and publication

`doom pkg build DIRECTORY --compiler FILE -o OUTPUT` invokes the selected
DOOM compiler to resolve the locked package and emit DLI in a temporary
directory. The driver verifies the DLI and hands it to the existing native
backend. Build options such as backend, release mode, C link inputs, or
object output go to the native driver. `--std-dir` goes to the DOOM
frontend, and `DOOM_REGISTRY` supplies the registry directory when set.
The compiler path is an explicit executable selected by the caller.

`doom pkg publish DIRECTORY --compiler FILE` creates an isolated staging
directory inside the configured filesystem registry. The DOOM compiler
selects and copies the source snapshot, checks the staged fingerprint,
validates that the package is versioned and uses only registry dependencies,
and checks the staged entry and its imports with a freshly resolved plan.
The publication stage carries no lockfile. The host driver reads the
validated release identity, renames the entire stage into the version
directory, and cleans up the stage on failure. Two publishers racing for
the same version can install only one complete release.

The existing Rust-only workflows remain available through the same
driver. Native code generation, the host linker, and final directory
installation still run through the host driver. Publication uses the
DOOM manifest subset and existing filesystem registry limits. DVM 22 adds
recoverable single-directory creation through `std/files.makeDirectory`.
