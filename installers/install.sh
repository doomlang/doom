#!/bin/sh
# Install DOOM on macOS and Linux:
#
#   curl -fsSL https://doom-lang.org/install.sh | sh
#
# Options, also accepted after `| sh -s --`:
#   --version VERSION   install this version instead of the latest one
#   --dir DIRECTORY     install here instead of ~/.doom
#   --no-path           do not change the start file of the shell
#
# DOOM_VERSION and DOOM_INSTALL do the same as the first two. DOOM_DOWNLOADS
# replaces the address of the releases, for mirrors.
set -eu

main() {
    downloads=${DOOM_DOWNLOADS:-https://github.com/doomlang/doom/releases}
    version=${DOOM_VERSION:-}
    directory=${DOOM_INSTALL:-}
    path=yes
    while [ $# -gt 0 ]; do
        case $1 in
        --version | --dir)
            [ $# -ge 2 ] || fail "$1 needs a value"
            if [ "$1" = --dir ]; then directory=$2; else version=$2; fi
            shift 2
            ;;
        --no-path) path=no && shift ;;
        -h | --help) usage && exit 0 ;;
        *) fail "unknown option '$1', see --help" ;;
        esac
    done
    if [ -z "$directory" ]; then
        [ -n "${HOME:-}" ] || fail "HOME is not set, choose a directory with --dir"
        directory=$HOME/.doom
    fi
    case $directory in
    /*) ;;
    *) directory=$PWD/$directory ;;
    esac

    find_system
    need tar
    need mktemp
    find_version
    # Only an earlier installation is replaced, never files of the user.
    if [ ! -f "$directory/installed" ] && [ -d "$directory" ] && [ -n "$(ls -A "$directory")" ]; then
        fail "$directory has other files in it, choose another directory with --dir"
    fi

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    name=doom-$version-$machine-$system
    say "Downloading DOOM $version for $system on $machine"
    download "$downloads/download/v$version/$name.tar.gz" "$work/doom.tar.gz" ||
        fail "there is no DOOM $version for $system on $machine at $downloads"
    download "$downloads/download/v$version/$name.tar.gz.sha256" "$work/sum" ||
        fail "the checksum of the download is missing"
    expected=$(cut -d' ' -f1 "$work/sum")
    actual=$(checksum "$work/doom.tar.gz")
    [ -n "$expected" ] && [ "$expected" = "$actual" ] || fail "the download is damaged: its checksum is $actual instead of $expected"
    tar -xzf "$work/doom.tar.gz" -C "$work"
    "$work/$name/bin/doom" version >/dev/null 2>&1 ||
        fail "the program does not run on this system. Build it from source: https://github.com/doomlang/doom#build-from-source"

    # `installed` lists what belongs to DOOM, for updates and the uninstaller.
    mkdir -p "$directory"
    ls "$work/$name" >"$work/list"
    if [ -f "$directory/installed" ]; then
        while read -r part; do
            case $part in '' | . | .. | */*) ;; *) rm -rf "${directory:?}/$part" ;; esac
        done <"$directory/installed"
    fi
    cp "$work/list" "$directory/installed"
    while read -r part; do mv "$work/$name/$part" "$directory/"; done <"$work/list"
    if [ "$path" = yes ]; then add_path; fi

    say "Installed DOOM $version in $directory"
    if ! command -v "${DOOM_CC:-clang}" >/dev/null 2>&1; then
        say ""
        if [ -d "$directory/lib/doom/prebuilt" ]; then
            say "Optimized programs and C code need a C compiler. To get Clang:"
        else
            say "DOOM needs a C compiler to build programs. Install Clang:"
        fi
        say "  $(clang_hint)"
    fi
    say ""
    case ":$PATH:" in
    *":$directory/bin:"*) say "Start with:" ;;
    *)
        say "Open a new terminal, or run this in the current one:"
        say "  export PATH=\"$directory/bin:\$PATH\""
        say "Then start with:"
        ;;
    esac
    say "  doom init hello && cd hello && doom run"
}

usage() {
    cat <<'TEXT'
Install DOOM. Usage: install.sh [OPTIONS]
  --version VERSION   install this version instead of the latest one
  --dir DIRECTORY     install here instead of ~/.doom
  --no-path           do not change the start file of the shell
TEXT
}

say() { printf '%s\n' "$*"; }

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

need() { command -v "$1" >/dev/null 2>&1 || fail "${2:-'$1'} is missing"; }

find_system() {
    case $(uname -s) in
    Darwin) system=macos ;;
    Linux) system=linux ;;
    MINGW* | MSYS* | CYGWIN*) fail "use the installer for Windows: irm https://doom-lang.org/install.ps1 | iex" ;;
    *) fail "there are no archives for $(uname -s). Build DOOM from source: https://github.com/doomlang/doom#build-from-source" ;;
    esac
    machine=$(uname -m)
    case $machine in
    arm64 | aarch64) machine=aarch64 ;;
    x86_64 | amd64) machine=x86_64 ;;
    *) fail "there are no archives for $machine. Build DOOM from source: https://github.com/doomlang/doom#build-from-source" ;;
    esac
    # A shell that runs translated reports the wrong processor.
    if [ "$system" = macos ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then machine=aarch64; fi
}

# The address of the latest release ends with its tag.
find_version() {
    if [ -z "$version" ]; then
        if command -v curl >/dev/null 2>&1; then
            version=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$downloads/latest") || version=
        else
            need wget "'curl' or 'wget'"
            version=$(wget -S --spider "$downloads/latest" 2>&1 | sed -n 's/^ *[Ll]ocation: *\([^ ]*\).*/\1/p' | tail -1)
        fi
        case $version in
        */tag/*) version=${version##*/} ;;
        *) fail "cannot find the latest release at $downloads" ;;
        esac
    fi
    version=${version#v}
    case $version in
    '' | *[!0-9A-Za-z.+-]*) fail "'$version' is not a version" ;;
    esac
}

download() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$2" "$1"
    else
        need wget "'curl' or 'wget'"
        wget -q -O "$2" "$1"
    fi
}

checksum() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        fail "'sha256sum' is missing"
    fi
}

# Add the programs to the search path of new terminals. The comment marks the
# line for the uninstaller.
add_path() {
    line="export PATH=\"$directory/bin:\$PATH\" # added by DOOM"
    shell=${SHELL:-sh}
    case ${shell##*/} in
    zsh) file=${ZDOTDIR:-$HOME}/.zshrc ;;
    bash) if [ "$system" = macos ]; then file=$HOME/.bash_profile; else file=$HOME/.bashrc; fi ;;
    fish)
        file=${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/doom.fish
        line="set -gx PATH \"$directory/bin\" \$PATH # added by DOOM"
        mkdir -p "${file%/*}"
        ;;
    *) file=$HOME/.profile ;;
    esac
    if grep -qsF "$line" "$file"; then return; fi
    # The file may end without a line break.
    if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then echo >>"$file"; fi
    printf '%s\n' "$line" >>"$file" || {
        say "Could not change $file. Add this line yourself:"
        say "  $line"
        return
    }
    say "Added $directory/bin to the search path in $file"
}

clang_hint() {
    if [ "$system" = macos ]; then
        echo "xcode-select --install"
    elif command -v apt-get >/dev/null 2>&1; then
        echo "sudo apt-get install clang"
    elif command -v dnf >/dev/null 2>&1; then
        echo "sudo dnf install clang"
    elif command -v pacman >/dev/null 2>&1; then
        echo "sudo pacman -S clang"
    elif command -v zypper >/dev/null 2>&1; then
        echo "sudo zypper install clang"
    else
        echo "https://releases.llvm.org"
    fi
}

# The whole script has arrived when this line runs.
main "$@"
