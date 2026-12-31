#!/bin/sh
# Remove DOOM from macOS and Linux:
#
#   curl -fsSL https://doom-lang.org/uninstall.sh | sh
#
# Options, also accepted after `| sh -s --`:
#   --dir DIRECTORY   where DOOM is, ~/.doom unless DOOM_INSTALL says otherwise
#   --all             also remove downloaded packages, finished builds, and the
#                     logins to registries
set -eu

main() {
    directory=${DOOM_INSTALL:-${HOME:-}/.doom}
    all=no
    while [ $# -gt 0 ]; do
        case $1 in
        --dir)
            [ $# -ge 2 ] || fail "--dir needs a value"
            directory=$2
            shift 2
            ;;
        --all) all=yes && shift ;;
        -h | --help)
            say "Remove DOOM. Usage: uninstall.sh [--dir DIRECTORY] [--all]"
            exit 0
            ;;
        *) fail "unknown option '$1', see --help" ;;
        esac
    done
    case $directory in
    /*) ;;
    *) directory=$PWD/$directory ;;
    esac
    [ -f "$directory/installed" ] || fail "there is no installation in $directory, choose the directory with --dir"

    # Only what the installer wrote goes away.
    while read -r part; do
        case $part in '' | . | .. | */*) ;; *) rm -rf "${directory:?}/$part" ;; esac
    done <"$directory/installed"
    rm -rf "$directory"/.upgrade-* "$directory"/.replaced-*
    rm -f "$directory/installed"
    rmdir "$directory" 2>/dev/null || say "Kept $directory, because it has other files in it"

    for file in "${ZDOTDIR:-$HOME}/.zshrc" "$HOME/.bash_profile" "$HOME/.bashrc" "$HOME/.profile" \
        "${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/doom.fish"; do
        remove_path "$file"
    done
    if [ "$all" = yes ]; then
        rm -rf "${DOOM_CACHE:-$HOME/.cache/doom}" "$HOME/.config/doom"
        say "Removed downloads, builds, and logins"
    else
        say "Kept ${DOOM_CACHE:-$HOME/.cache/doom} and $HOME/.config/doom, --all removes them"
    fi
    say "Removed DOOM from $directory"
}

# Take out the line of the installer. Writing into the same file keeps links
# and permissions.
remove_path() {
    grep -sF "# added by DOOM" "$1" | grep -qF "$directory/bin" || return 0
    rest=$(mktemp)
    DOOM_LINE="$directory/bin" awk '!(index($0, "# added by DOOM") && index($0, ENVIRON["DOOM_LINE"]))' "$1" >"$rest"
    if [ "${1##*/}" = doom.fish ] && ! grep -q . "$rest"; then rm -f "$1"; else cat "$rest" >"$1"; fi
    rm -f "$rest"
    say "Removed the search path from $1"
}

say() { printf '%s\n' "$*"; }

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

main "$@"
