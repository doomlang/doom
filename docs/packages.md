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
| `doom add tool` or `doom add tool@^1.2` | use the registry |
| `doom remove shapes` | remove a dependency |
| `doom update` | move to the newest allowed versions |
| `doom tree` | show the packages of a program |

A Git dependency can name a `tag`, a `branch`, or a `commit`. `package`
gives the real name of a dependency when the name on the left is an alias.

`import { area } from "pkg/shapes";` reads the library file of the package,
and `"pkg/shapes/circle"` the file `circle.dm` next to it. A package only
sees the dependencies in its own `doom.toml`, and itself under its own name,
which is how files in `tests` and `examples` use it.

`doom.lock` pins the version and the checksum of every dependency from Git or
the registry. Commit it. `--locked` fails instead of changing it, which suits
automated builds.

## Registry

```sh
doom login
doom search json
doom publish --check && doom publish
doom yank tool@1.2.3
```

Packages come from [doompkg.org](https://doompkg.org). `doom login` opens a page
there, where you allow this computer to publish. It also prints the address, for
computers without a browser. `doom login --token` reads an access token from
standard input instead, and `DOOM_TOKEN` replaces both.

A published version never changes. `doom yank` keeps new packages from choosing
it, and existing lock files still work. `doom add json@beta` takes the version
behind a tag. When a version or a package is deprecated, or has a security
problem that its owners made public, commands that choose or download it print a
warning. `doom pack` writes what `doom publish` would send into a file.

### Automated builds

With trusted publishing, no secret is stored. Name the repository and the
workflow in the settings of the package on the website. Then the build proves
what it is, and gets a token for this package and some minutes:

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: actions/checkout@v7
  - run: doom publish
```

GitLab CI gives the proof in a variable:

```yaml
publish:
  id_tokens:
    DOOM_ID_TOKEN:
      aud: packages
  script: doom publish
```

`doom publish` uses `DOOM_TOKEN` first, then the proof of a build, and then the
token of the last login. The first version of a package needs one of the tokens.

A published package needs a `version` and should have a `description`,
`license`, and `repository` in its `[package]` table. A `README.md` appears on
its page.

### Other registries

`doom login URL` or `DOOM_REGISTRY` chooses another registry. The
[registry server](https://github.com/doomlang/registry-server) is open source
and runs anywhere. `DOOM_REGISTRY` can also name a directory, for example on a
shared disk.
