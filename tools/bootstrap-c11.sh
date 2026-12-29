#!/bin/sh
# Build a DOOM compiler from a native or portable C11-capable seed.
set -eu

usage() {
    echo "Usage: bootstrap-c11.sh SEED_COMPILER NEW_OUTPUT_DIRECTORY [REFERENCE.dvm]" >&2
    echo "       bootstrap-c11.sh --vm DOOM_RUNNER SEED.dvm NEW_OUTPUT_DIRECTORY [REFERENCE.dvm]" >&2
    exit 2
}

runner=
if [ "${1:-}" = --vm ]; then
    [ "$#" -ge 4 ] || usage
    runner=$2
    if [ -z "$runner" ] || ! command -v "$runner" >/dev/null 2>&1; then
        echo "DOOM runner must be an executable command" >&2
        exit 2
    fi
    shift 2
fi
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    usage
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
case $1 in
    /*) seed=$1 ;;
    *) seed=$PWD/$1 ;;
esac
case $2 in
    /*) output=$2 ;;
    *) output=$PWD/$2 ;;
esac

if [ -n "$runner" ]; then
    if [ ! -f "$seed" ] || [ ! -r "$seed" ]; then
        echo "Bytecode seed must be a readable file" >&2
        exit 2
    fi
elif [ ! -f "$seed" ] || [ ! -x "$seed" ]; then
    echo "Seed compiler must be an executable file" >&2
    exit 2
fi
reference=${3:-}
if [ "$#" -eq 3 ] && [ ! -f "$reference" ]; then
    echo "Bytecode reference must be an existing file" >&2
    exit 2
fi
case $(uname -s) in
    Darwin) set -- ;;
    Linux) set -- -lcrypto ;;
    *)
        echo "The C11 bootstrap supports Darwin and Linux" >&2
        exit 2 ;;
esac

mkdir "$output"
if [ -n "$runner" ]; then
    "$runner" run "$seed" --fuel "${DOOM_BOOTSTRAP_FUEL:-2000000000}" -- emit --kind c-source "$root/compiler/emit.dm" \
        -o "$output/seed.c" --std-dir "$root/std"
else
    "$seed" emit --kind c-source "$root/compiler/emit.dm" \
        -o "$output/seed.c" --std-dir "$root/std"
fi
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -DDOOM_SHA256 -I "$root/runtime" \
    "$output/seed.c" "$root/runtime/bytes.c" "$@" -o "$output/stage"
"$output/stage" emit --kind c-source "$root/compiler/emit.dm" \
    -o "$output/reproduced.c" --std-dir "$root/std"
cmp "$output/seed.c" "$output/reproduced.c"
"$output/stage" emit "$root/compiler/emit.dm" \
    -o "$output/doomc.dvm" --std-dir "$root/std"
if [ -n "$reference" ]; then
    cmp "$reference" "$output/doomc.dvm"
fi
mv "$output/stage" "$output/doomc"
printf '%s\n' "$output/doomc"
