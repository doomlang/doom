#!/bin/sh
# Compare DOOM programs with equivalent ones in C, Rust, and Go. DOOM and C use
# the same C compiler with -O2. Prints the median user and system time of RUNS
# runs in seconds, and "-" for languages that are not installed.
set -eu
cd "$(dirname "$0")"
runs=${RUNS:-5}
doom=${DOOM:-../build/doom}
cc=${CC:-clang}
out=$(mktemp -d)
trap 'rm -r "$out"' EXIT

build() {
    case $2 in
    doom) "$doom" build "$1.dm" --release --cc "$cc" -o "$3" ;;
    c) [ -f "$1.c" ] && "$cc" -O2 "$1.c" -o "$3" -lm ;;
    rust) [ -f "$1.rs" ] && command -v rustc >/dev/null && rustc -C opt-level=3 "$1.rs" -o "$3" ;;
    go) [ -f "$1.go" ] && command -v go >/dev/null && go build -o "$3" "$1.go" ;;
    esac
}

median() {
    for _ in $(seq "$runs"); do
        { /usr/bin/time -p "$1" > "$out/output"; } 2>&1 | awk '/^(user|sys)/ { sum += $2 } END { print sum }'
    done | sort -n | awk '{ all[NR] = $1 } END { printf "%.2f", all[int((NR + 1) / 2)] }'
}

printf '%-10s %8s %8s %8s %8s\n' program doom c rust go
for source in *.dm; do
    name=${source%.dm}
    printf '%-10s' "$name"
    for language in doom c rust go; do
        if build "$name" $language "$out/$name-$language"; then
            printf ' %8s' "$(median "$out/$name-$language")"
            [ $language = doom ] && cp "$out/output" "$out/expected"
            cmp "$out/output" "$out/expected"
        else
            printf ' %8s' -
        fi
    done
    echo
done
