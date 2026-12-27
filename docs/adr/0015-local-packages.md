# 0015 Resolve local packages from locked manifests

The Rust driver resolves a graph of explicitly declared local path dependencies.
A package declares a name and a relative entry module in `doom.toml`. A named
import from `pkg/ALIAS` resolves that alias in the importing package and loads
the dependency's entry module through the existing module resolver. Normal
module visibility rules still apply. Relative imports stay inside their
package during package commands.

Package roots are canonicalized for cycle detection and deduplication.
The resolver visits dependency aliases in sorted order. The versioned
`doom.lock` records manifests by SHA-256 and edges by graph index, without
embedding machine-specific canonical paths. Manifest changes require re-locking.
Local source files remain editable, and the lockfile pins resolution metadata
rather than the package's source contents.

A package may declare a SemVer `version` in its `[package]` table. A
`{ path = "../math", version = "^1.2" }` dependency validates the specified
path's version. A `{ versions = "../vendor/math", version = "^1.2" }`
dependency selects from immediate subdirectories with SemVer names. The
selected manifest version must match its directory name. Selection uses
the highest matching SemVer, with build metadata providing a deterministic
tie-break. Prerelease matching follows SemVer requirements. Each scoped
dependency resolves independently, which allows multiple versions in one
graph. A broken selected package is reported as an error.

`doom pkg lock` explicitly regenerates the lockfile and publishes it
atomically. `pkg check`, `pkg run`, `pkg emit`, and `pkg build` verify the
lockfile before compilation. Locked commands resolve the recorded version
directly, so adding a newer candidate only affects an explicit re-lock.
Older unversioned local manifests and lockfiles remain valid.

Each command accepts the package directory, defaulting to the current
directory. `pkg build` accepts the same native options as source builds,
including backend, release, link inputs, and output path.
`doom pkg plan` exports the locked graph for DOOM-written module
resolution. Manifest parsing and version selection remain in the Rust driver.
See the [package plan ADR](0020-locked-package-plans.md).

## Shared-filesystem registry and publication

`DOOM_REGISTRY` points to an existing filesystem directory that readers and
publishers may share. Registry dependencies name a package and a SemVer
requirement independently of the import alias. Their version directories use
the same selection order as local version directories.

`doom pkg publish` stages the root manifest and regular `.dm` files.
Hidden entries and `target` are skipped. The publisher checks the staged
project, requires a package version, and accepts only registry dependencies
in a published manifest. A directory rename publishes the checked snapshot
in one step. Concurrent publishers of a version leave one complete release.
The consumer resolves transitive version requirements when generating its
own lockfile.

Registry lock records carry a release checksum in addition to the manifest
checksum. The checksum covers sorted relative paths and file contents.
Locked builds verify it before compilation and load sources only from the
release file set. Local dependencies retain their editable-source behavior.
The registry filesystem is administered by trusted publishers. Network
transport, server authentication, and remote publishing are unimplemented.
