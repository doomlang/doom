#!/bin/sh
# Build the compiler with only a C compiler and prove that it reproduces
# itself. The result is build/doom.
set -eu
cd "$(dirname "$0")/.."
cc=${DOOM_CC:-${CC:-clang}}
export DOOM_CC="$cc" DOOM_HOME="$PWD"
mkdir -p build
$cc -std=gnu11 -O1 -w -fno-strict-aliasing -fwrapv -Ibootstrap \
    bootstrap/doom.c bootstrap/doom_rt.c -o build/doom-seed -lm -pthread
build/doom-seed build compiler/main.dm --release -o build/doom
build/doom build compiler/main.dm --emit c -o build/stage1.c
build/doom build compiler/main.dm --release -o build/doom-stage2
build/doom-stage2 build compiler/main.dm --emit c -o build/stage2.c
cmp build/stage1.c build/stage2.c
echo "build/doom reproduces itself"
