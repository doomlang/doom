#!/bin/sh
# Stage a local release candidate for the current host.
set -eu

if [ "$#" -ne 1 ]; then
    echo "Usage: stage-release.sh NEW_OUTPUT_DIRECTORY" >&2
    exit 2
fi
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
case $1 in
    /*) output=$1 ;;
    *) output=$PWD/$1 ;;
esac
case "$(uname -s):$(uname -m)" in
    Darwin:arm64) target=aarch64-apple-darwin ;;
    Linux:x86_64) target=x86_64-unknown-linux-gnu ;;
    Linux:aarch64) target=aarch64-unknown-linux-gnu ;;
    *) echo "Release candidates support macOS ARM64, Linux x86-64, and Linux ARM64" >&2; exit 2 ;;
esac

cd "$root"
# The bundled compiler sources and the compiler built from the checkout
# must correspond to the same revision.
inputs=$(git status --porcelain --untracked-files=all -- \
    Cargo.toml Cargo.lock bootstrap/rust compiler runtime std examples)
if [ -n "$inputs" ]; then
    echo "Commit release inputs before staging a candidate" >&2
    exit 2
fi
revision=$(git rev-parse --verify HEAD)
if [ -e "$output" ] || [ -L "$output" ]; then
    echo "Release output already exists: $output" >&2
    exit 2
fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM

# Build and package the same committed revision even if the checkout
# changes while the bootstrap is running.
snapshot=$work/source
mkdir "$snapshot"
git archive "$revision" Cargo.toml Cargo.lock bootstrap/rust compiler runtime std examples \
    tools/bootstrap-c11.sh tools/smoke-release.sh docs/release-bundle.md > "$work/sources.tar"
tar -xf "$work/sources.tar" -C "$snapshot"
cd "$snapshot"

build=$root/target
cargo build --locked --release --workspace --target "$target" --target-dir "$build"
binaries=$work/tools
mkdir "$binaries"
cp "$build/$target/release/doom" "$build/$target/release/doom-bootstrap" "$binaries/"
"$binaries/doom" emit --kind bytecode compiler/emit.dm -o "$work/stage1.dvm"
"$binaries/doom" run "$work/stage1.dvm" --fuel 800000000 -- \
    emit compiler/emit.dm --std-dir std -o "$work/reference.dvm"
"$snapshot/tools/bootstrap-c11.sh" --vm "$binaries/doom" "$work/reference.dvm" \
    "$work/c11" "$work/reference.dvm"

bundle=$work/bundle
mkdir -p "$bundle/bin" "$bundle/libexec"
cp "$binaries/doom" "$binaries/doom-bootstrap" "$bundle/bin/"
cp "$work/c11/doomc" "$bundle/bin/doomc"
cp "$work/c11/doomc.dvm" "$bundle/libexec/doomc.dvm"
cp -R std runtime examples compiler "$bundle/"
cp docs/release-bundle.md "$bundle/README.md"
{
    "$bundle/bin/doom" --version
    "$bundle/bin/doomc" --version
    printf 'Revision %s\nTarget %s\n' "$revision" "$target"
    rustc --version
    "${CC:-cc}" --version
    if [ "$(uname -s)" = Linux ]; then
        getconf GNU_LIBC_VERSION
        for name in doom doom-bootstrap doomc; do
            versions=$(LC_ALL=C readelf --wide --version-info "$bundle/bin/$name")
            latest=$(printf '%s\n' "$versions" | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' | sort -V | tail -n 1)
            printf '%s highest glibc symbol version: %s\n' "$name" "${latest:-none}"
        done
    fi
} > "$bundle/BUILD-INFO.txt"
"$snapshot/tools/smoke-release.sh" "$bundle"
mkdir -p "$(dirname "$output")"
mkdir "$output"
cp -R "$bundle/." "$output/"
printf '%s\n' "$output"
