#!/bin/sh
# Compare DOOM programs with equivalent C programs. Both use the same C
# compiler and -O2. Prints the median user time of RUNS runs in seconds.
set -eu
cd "$(dirname "$0")"
runs=${RUNS:-5}
doom=${DOOM:-../build/doom}
cc=${CC:-clang}
out=$(mktemp -d)
trap 'rm -r "$out"' EXIT

median() {
    for _ in $(seq "$runs"); do
        { /usr/bin/time -p "$1" > "$out/output"; } 2>&1 | awk '/^user/ { print $2 }'
    done | sort -n | awk '{ all[NR] = $1 } END { print all[int((NR + 1) / 2)] }'
}

printf '%-10s %8s %8s\n' program doom c
for source in *.dm; do
    name=${source%.dm}
    "$doom" build "$source" --release --cc "$cc" -o "$out/$name-doom"
    "$cc" -O2 "$name.c" -o "$out/$name-c" -lm
    first=$(median "$out/$name-doom")
    cp "$out/output" "$out/expected"
    second=$(median "$out/$name-c")
    cmp "$out/output" "$out/expected"
    printf '%-10s %8s %8s\n' "$name" "$first" "$second"
done
