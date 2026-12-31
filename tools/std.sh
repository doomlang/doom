#!/bin/sh
# Put the standard library together as a package for the registry and test it.
#
#   sh tools/std.sh            build and test build/std
#   sh tools/std.sh publish    do the same, then send it to the registry
#
# DOOM names another compiler than build/doom, for example an older release.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
action=${1:-check}
case $action in
check | publish) ;;
*) echo "usage: tools/std.sh [check|publish]" >&2; exit 2 ;;
esac
doom=${DOOM:-$root/build/doom}
package=$root/build/std
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' packages/std/doom.toml)

if [ "$action" = publish ] && [ -n "$(git status --porcelain -- std runtime packages/std LICENSE)" ]; then
    echo "commit the changes to the library first, so that $version can be found again" >&2
    exit 1
fi

rm -rf "$package"
mkdir -p "$package"
cp packages/std/doom.toml packages/std/README.md LICENSE "$package/"
cp -R std runtime "$package/"
find "$package" -name .DS_Store -delete

# The library passes its tests, with its own runtime.
DOOM_HOME=$package "$doom" test tests/std

# A project that asks for the package gets this copy.
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
(
    cd "$work"
    "$doom" init sample
    cd sample
    "$doom" add std --path "$package"
    "$doom" run
)
cd "$package"
"$doom" publish --check
if [ "$action" = publish ]; then "$doom" publish; fi
