#!/bin/sh
# Test a staged bundle from an unrelated working directory.
set -eu

if [ "$#" -ne 1 ]; then
    echo "Usage: smoke-release.sh BUNDLE_DIRECTORY" >&2
    exit 2
fi
bundle=$(CDPATH= cd -- "$1" && pwd -P)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM

expect_exit() {
    expected=$1
    shift
    actual=0
    "$@" || actual=$?
    if [ "$actual" -ne "$expected" ]; then
        printf 'Expected exit %s, got %s from %s\n' "$expected" "$actual" "$1" >&2
        exit 1
    fi
}

cd "$work"
doom=$bundle/bin/doom
doomc=$bundle/bin/doomc
std=$bundle/std
examples=$bundle/examples
"$doom" --version
"$bundle/bin/doom-bootstrap" --version
"$doomc" --version
expect_exit 55 "$doom" run "$examples/fibonacci.dm"
"$doom" build "$examples/fibonacci.dm" --release -o fibonacci
expect_exit 55 ./fibonacci
"$doomc" emit "$examples/modules/main.dm" -o modules.dvm
expect_exit 42 "$doom" run modules.dvm
"$doom" run "$bundle/libexec/doomc.dvm" -- --version > portable-version
"$doomc" --version > native-version
cmp native-version portable-version

"$doomc" emit --std-dir "$std" --kind c-source "$examples/sum_file.dm" -o sum.c
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -I "$bundle/runtime" \
    sum.c "$bundle/runtime/bytes.c" -o sum
printf '30\n-5\n17\n' > numbers.txt
./sum numbers.txt > result
printf '42\n' > expected
cmp expected result

mkdir project
cp "$examples/fibonacci.dm" project/main.dm
printf '[package]\nname = "release-smoke"\nentry = "main.dm"\n' > project/doom.toml
"$doom" pkg lock project
"$doom" pkg build project --compiler "$doomc" --std-dir "$std" --release -o package-app
expect_exit 55 ./package-app
printf 'DOOM bundle smoke tests passed\n'
