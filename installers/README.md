# Installers

The website serves these files as they are:

| Address | File |
|---|---|
| `https://doom-lang.org/install.sh` | [install.sh](install.sh) |
| `https://doom-lang.org/uninstall.sh` | [uninstall.sh](uninstall.sh) |
| `https://doom-lang.org/install.ps1` | [install.ps1](install.ps1) |
| `https://doom-lang.org/uninstall.ps1` | [uninstall.ps1](uninstall.ps1) |

They must be plain text, without a page around them. The installers download
an archive that [the release workflow](../.github/workflows/release.yml) built
from the releases on GitHub, compare its checksum, and start the program once
before they replace an older version. The comments at the top of each file
list the options.

## Where things go

| | macOS and Linux | Windows |
|---|---|---|
| Program and library | `~/.doom` | `%LOCALAPPDATA%\doom` |
| Search path | one marked line in the start file of the shell | the `Path` of the user |
| Downloads and builds | `~/.cache/doom` | `%LOCALAPPDATA%\.cache\doom` |
| Logins | `~/.config/doom` | `%APPDATA%\.config\doom` |

`installed` in the first directory lists what belongs to DOOM. Updates and the
uninstaller touch nothing else, and downloads, builds, and logins only go away
with `--all`.

## Test

`doom test tests/tools/installers.dm` installs, updates, and removes a made-up
release on macOS and Linux. `tools/test-installers.ps1` does the same on
Windows.
