# Packages

A package is a directory with a `doom.toml`. `doom init NAME` creates one, and
`doom init NAME --lib` a library.

```toml
[package]
name = "app"
version = "0.1.0"
main = "src/main.dm"       # default
library = "src/lib.dm"     # default

[dependencies]
shapes = { path = "../shapes" }
colors = { git = "https://example.com/colors.git", tag = "v1.2.0" }
tool = "^1.2"

[build]
native = ["c/fast.c"]      # C files to compile
link = ["-lsqlite3"]       # linker arguments
cflags = ["-DFAST"]        # C compiler arguments
```

Inside a package, `doom check`, `build`, `run`, and `test` need no file name.
Results go to `target/debug` and `target/release`.

## Dependencies

| Command | |
|---|---|
| `doom add shapes --path ../shapes` | use a directory |
| `doom add colors --git URL` | use a Git repository |
| `doom add tool --version "^1.2"` | use the registry |
| `doom remove shapes` | remove a dependency |
| `doom update` | move to the newest allowed versions |
| `doom tree` | show the packages of a program |

A Git dependency can name a `tag`, a `branch`, or a `commit`. `package`
gives the real name of a dependency when the name on the left is an alias.

`import { area } from "pkg/shapes";` reads the library file of the package,
and `"pkg/shapes/circle"` the file `circle.dm` next to it. A package only
sees the dependencies in its own `doom.toml`.

`doom.lock` pins the version and the checksum of every dependency from Git or
the registry. Commit it. `--locked` fails instead of changing it, which suits
automated builds.

## Registry

The registry is a directory named by `DOOM_REGISTRY`, for example on a shared
disk or in a repository. `doom publish` copies the package there as
`NAME/VERSION`. A published version never changes. There is no hosted
registry.
