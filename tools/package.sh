#!/bin/sh
# Build a release archive from committed files and test it outside of the
# repository. Usage: tools/package.sh [OUTPUT_DIRECTORY]
set -eu
cd "$(dirname "$0")/.."
root=$PWD
output=${1:-build/release}
mkdir -p "$output"
output=$(cd "$output" && pwd)
sh tools/bootstrap.sh
version=$(build/doom version | cut -d' ' -f2)
suffix=
case $(uname -s) in
Darwin) system=macos ;;
Linux) system=linux ;;
MINGW* | MSYS* | CYGWIN*) system=windows suffix=.exe ;;
*) system=$(uname -s | tr 'A-Z' 'a-z') ;;
esac
machine=$(uname -m)
[ "$machine" = arm64 ] && machine=aarch64
name=doom-$version-$machine-$system
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
mkdir -p "$work/$name/bin" "$work/$name/lib/doom"
cp "build/doom$suffix" "$work/$name/bin/"
git archive HEAD std runtime | tar -xf - -C "$work/$name/lib/doom"
git archive HEAD README.md CHANGELOG.md assets docs skills examples editors tools/debugger.py | tar -xf - -C "$work/$name"
[ ! -f LICENSE ] || cp LICENSE "$work/$name/"

# The archive must work without the repository.
unset DOOM_HOME
"$work/$name/bin/doom" @prepare
(
    cd "$work"
    export DOOM_CACHE="$work/cache"
    "$name/bin/doom" version
    "$name/bin/doom" run "$name/examples/shapes.dm"
    "$name/bin/doom" docs agents >/dev/null
    [ "$("$name/bin/doom" eval '6 * 7')" = 42 ]
    "$name/bin/doom" init sample
    cd sample
    "../$name/bin/doom" skill
    test -s .claude/skills/doom/SKILL.md
    "../$name/bin/doom" build --release
    "../$name/bin/doom" test
    "../$name/bin/doom" run

    # Most programs need no C compiler.
    export DOOM_CACHE="$work/other"
    doom="$work/$name/bin/doom"
    PATH=/nowhere
    "$doom" run
    "$doom" test
    "$doom" build
    [ "$("$doom" eval '6 * 7')" = 42 ]
)
archive=$name.tar.gz
[ "$system" = windows ] && archive=$name.zip
rm -f "$output/$archive"
if [ "$system" = windows ]; then
    (cd "$work" && zip -qr "$output/$archive" "$name")
else
    tar -czf "$output/$archive" -C "$work" "$name"
fi
cd "$output"
if command -v sha256sum >/dev/null; then
    sha256sum "$archive" > "$archive.sha256"
else
    shasum -a 256 "$archive" > "$archive.sha256"
fi
echo "$output/$archive"
