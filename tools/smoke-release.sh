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
driver_version=$("$doom" --version)
bootstrap_version=$("$bundle/bin/doom-bootstrap" --version)
compiler_version=$("$doomc" --version)
version=${driver_version#doom }
if [ "$bootstrap_version" != "doom-bootstrap $version" ] || \
    [ "$compiler_version" != "doomc $version (DOOM compiler)" ]; then
    printf 'Release tool versions disagree: %s, %s, %s\n' \
        "$driver_version" "$bootstrap_version" "$compiler_version" >&2
    exit 1
fi
printf '%s\n' "$driver_version" "$bootstrap_version" "$compiler_version"
expect_exit 55 "$doom" run "$examples/fibonacci.dm"
"$doom" build "$examples/fibonacci.dm" --release -o fibonacci
expect_exit 55 ./fibonacci
"$doomc" emit "$examples/modules/main.dm" -o modules.dvm
expect_exit 42 "$doom" run modules.dvm
portable=$bundle/libexec/doomc.dvm
"$doom" run "$portable" --fuel 40000000 -- emit "$examples/modules/main.dm" -o modules-portable.dvm
cmp modules.dvm modules-portable.dvm
"$doom" run "$portable" -- --version > portable-version
"$doomc" --version > native-version
cmp native-version portable-version

"$doomc" emit --std-dir "$std" --kind c-source "$examples/sum_file.dm" -o sum.c
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -I "$bundle/runtime" \
    sum.c "$bundle/runtime/bytes.c" -o sum
printf '30\n-5\n17\n' > numbers.txt
./sum numbers.txt > result
printf '42\n' > expected
cmp expected result

"$doomc" emit --kind c-source "$examples/c_interop.dm" -o c-interop.c
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror \
    c-interop.c "$examples/c_interop.c" -o c-interop
./c-interop > c-interop-result
printf 'C ABI round trip OK\n' > c-interop-expected
cmp c-interop-expected c-interop-result

mkdir project
cp "$examples/fibonacci.dm" project/main.dm
printf '[package]\nname = "release-smoke"\nentry = "main.dm"\n' > project/doom.toml
"$doom" pkg lock project
"$doom" pkg build project --compiler "$doomc" --std-dir "$std" --release -o package-app
expect_exit 55 ./package-app
printf 'DOOM bundle smoke tests passed\n'
