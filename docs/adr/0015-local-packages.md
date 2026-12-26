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

`doom pkg lock` explicitly regenerates the lockfile and publishes it
atomically. `pkg check`, `pkg run`, and `pkg emit` verify the lockfile before
compilation. Each accepts the package directory, defaulting to the current
directory. This initial schema has local paths and entry imports. Registry,
version solving, publishing, native package builds, and a DOOM-written
manifest resolver remain future work.
