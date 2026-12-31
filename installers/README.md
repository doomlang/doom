# Installers

These scripts are what you run when you install DOOM with one line. Read them
here first if you like.

| | macOS and Linux | Windows |
|---|---|---|
| Install or update | [install.sh](install.sh) | [install.ps1](install.ps1) |
| Uninstall | [uninstall.sh](uninstall.sh) | [uninstall.ps1](uninstall.ps1) |

```sh
curl -fsSL https://doom-lang.org/install.sh | sh
curl -fsSL https://doom-lang.org/uninstall.sh | sh
```

Later, `doom upgrade` does the same as running the installer again.

The installer downloads a [release](https://github.com/doomlang/doom/releases),
compares its checksum, and starts the new version once before it replaces an old
one. To choose a version or another directory:

```sh
curl -fsSL https://doom-lang.org/install.sh | sh -s -- --version 0.3.0 --dir ~/tools/doom
```

The comment at the top of each script lists all options.

## What ends up where

| | macOS and Linux | Windows |
|---|---|---|
| The program and its library | `~/.doom` | `%LOCALAPPDATA%\doom` |
| Search path | one marked line in the start file of your shell | the `Path` of your user |
| Downloads and builds | `~/.cache/doom` | `%LOCALAPPDATA%\.cache\doom` |
| Logins | `~/.config/doom` | `%APPDATA%\.config\doom` |

The uninstaller only removes files that DOOM put there. It keeps downloads,
builds, and logins unless you add `--all`, or set `DOOM_UNINSTALL_ALL` on Windows.

## For maintainers

`doom-lang.org` has to serve the four files as plain text under the same names,
and keep them up to date with this directory.

`doom test tests/tools/installers.dm` installs, updates, and removes a made-up
release on macOS and Linux, and `tools/test-installers.ps1` does the same on
Windows.
