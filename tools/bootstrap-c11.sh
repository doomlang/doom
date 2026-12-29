#!/bin/sh
# Build a DOOM compiler from a seed that supports emit --kind c-source.
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: bootstrap-c11.sh SEED_COMPILER NEW_OUTPUT_DIRECTORY" >&2
    exit 2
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

if [ ! -f "$seed" ] || [ ! -x "$seed" ]; then
    echo "Seed compiler must be an executable file" >&2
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
"$seed" emit --kind c-source "$root/compiler/emit.dm" \
    -o "$output/seed.c" --std-dir "$root/std"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -DDOOM_SHA256 -I "$root/runtime" \
    "$output/seed.c" "$root/runtime/bytes.c" "$@" -o "$output/stage"
"$output/stage" emit --kind c-source "$root/compiler/emit.dm" \
    -o "$output/reproduced.c" --std-dir "$root/std"
cmp "$output/seed.c" "$output/reproduced.c"
mv "$output/stage" "$output/doomc"
printf '%s\n' "$output/doomc"
