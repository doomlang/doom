# Packages

A package is a directory with a `doom.toml`. It can be a program, a library, or
both. `doom new hello` creates a program and `doom new shapes --lib` a library.

- [The manifest](#the-manifest)
- [Using packages](#using-packages)
- [The standard library](#the-standard-library)
- [Publishing](#publishing)
- [Publishing from CI](#publishing-from-ci)
- [Other registries](#other-registries)

## The manifest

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

[build.windows]            # more of them for one system
link = ["-luser32"]
```

Only `name` is required. `doom = "^0.4"` under `[package]` names the oldest
compiler that the package works with, and older ones refuse to build it. Newer ones
try it. If you know that it does not work with them, write `doom = ">=0.4 <0.6"`.

The other systems are `[build.macos]`, `[build.linux]`, and `[build.wasi]`. If
your program has windows, set `console = false` under `[build]`. Windows then
opens no console for what `doom build` makes. The setting only counts in the
package of the program itself.

Inside a package, `doom check`, `build`, `run`, and `test` need no file name.
Finished programs are in `target/debug` and `target/release`.

## Using packages

Find a package on [doompkg.org](https://doompkg.org) or with `doom search`, and
add it:

```sh
doom search json
doom add tool
```

Then import it:

```text
import { area } from "pkg/shapes";
import { circle } from "pkg/shapes/circle";
```

The first line reads the library file of the package, and the second one the
file `circle.dm` next to it.

| Command | |
|---|---|
| `doom add tool` | add the newest version |
| `doom add tool@^1.2` | add a version that fits |
| `doom add tool@beta` | add the version behind a tag |
| `doom add shapes --path ../shapes` | use a directory on your computer |
| `doom add colors --git URL` | use a Git repository. `--tag`, `--branch`, and `--commit` choose a version |
| `doom remove shapes` | remove a dependency |
| `doom update` | move to the newest versions that fit |
| `doom tree` | show all packages of your program |

If you want another name for a dependency than its own, write
`short = { package = "very-long-name", version = "^1" }`.

A package can only import what its own `doom.toml` lists. Files in `tests` and
`examples` import your package by its name, like others do.

### The lock file

`doom.lock` stores the exact version and checksum of each dependency. Commit it,
and everyone builds the same program. In CI, add `--locked`: the build then
fails instead of changing the file.

You get a warning when you choose or download a version that is deprecated or
has a known security problem.

## The standard library

`std` comes with the compiler, so you never have to add it. You can still do so:

```sh
doom add std
```

Your project then uses the version in its `doom.lock` instead of the one that
came with your compiler. That is useful when you need a fix before the next
compiler release, or want everyone on your team to have the same library. The
imports stay the same, and `doom remove std` goes back.

`std` 0.4.x works with `doom` 0.4.x. If a version needs a newer compiler than
yours, `doom` tells you.

A program has only one standard library. If your dependencies ask for `std` too,
the newest of those versions is used.

`doom eval` and `doom docs` always use the library of the compiler.

## Publishing

First describe your package in `doom.toml`. A `version` is required, and a
`description`, a `license`, and a `repository` help others find and trust it. If
there is a `README.md`, it appears on the page of the package.

```sh
doom login
doom publish --check
doom publish
```

`doom login` opens doompkg.org, where you allow this computer to publish. It also
prints the address, in case there is no browser. `--check` looks for problems
without publishing anything.

You cannot change or replace a published version. If one is broken, take it back
with `doom yank tool@1.2.3`. New projects no longer choose it, and projects that
already use it keep working. `doom pack` writes the archive that would be
published to a file, in case you want to look at it.

For computers without a person, create an access token on the website and set
`DOOM_TOKEN`, or pass it to `doom login --token` on standard input.

## Publishing from CI

GitHub Actions and GitLab CI can publish without a stored password. This is
called trusted publishing: the build proves which repository and workflow it
belongs to, and the registry gives it a token that works for a few minutes and
for this package only.

Publish the first version yourself. Then open the settings of the package on
doompkg.org, and enter the repository and the name of the workflow file.

On GitHub:

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: actions/checkout@v7
  - uses: doomlang/setup-doom@v1
    with:
      cache: false
  - run: doom test
  - run: doom publish
```

On GitLab:

```yaml
publish:
  id_tokens:
    DOOM_ID_TOKEN:
      aud: packages
  script: doom publish
```

If several of them are there, `doom publish` uses `DOOM_TOKEN` first, then the
proof of the build, and then your login.

## Other registries

`doom login URL` or the variable `DOOM_REGISTRY` choose another registry. For
a small team, a directory on a shared disk is enough:
`DOOM_REGISTRY=/shared/packages`.
