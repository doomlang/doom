#!/bin/sh
# Regenerate the C seed from the current sources. Run this after a change
# that the previous seed can no longer compile.
set -eu
cd "$(dirname "$0")/.."
build/doom build compiler/main.dm --emit c -o bootstrap/doom.c
cp runtime/doom_rt.c runtime/doom_rt.h bootstrap/
