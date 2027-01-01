#!/bin/sh
# Start a program without a system on emulated computers. Needs QEMU and lld.
#
#     sh tools/bare-metal.sh [BACKEND...]
#
# DOOM_TEST_FLAGS adds flags like --release.
set -e
cd "$(dirname "$0")/.."
doom=${DOOM_TEST_BINARY:-build/doom}
here=tests/bare-metal
out=target/bare-metal
mkdir -p "$out"
cat > "$out/expected" <<EOF
squares: [1, 4, 9, 16, 25]
wide: 14999999999999999999999999999 4999999999999999791559868416
names: 2 null
text: true false
panic: index 7 is out of bounds for length 5 at $here/main.dm:61:15
EOF
for backend in "${@:-native}"; do
    for processor in arm64 x86_64; do
        case $processor in
        arm64) target=aarch64-linux-gnu start=0x40200000 machine="qemu-system-aarch64 -machine virt -cpu cortex-a72" ;;
        x86_64) target=x86_64-linux-gnu start=0x200000 machine="qemu-system-x86_64 -machine q35" ;;
        esac
        sed "s/= START/= $start/" "$here/link.ld" > "$out/link.ld"
        DOOM_BACKEND=$backend "$doom" build "$here/main.dm" $DOOM_TEST_FLAGS --freestanding --target $target --link "$here/$processor.S" --link -fuse-ld=lld \
            --link -static --link "-Wl,-T,$out/link.ld" -o "$out/$processor.elf"
        timeout 30 $machine -nographic -kernel "$out/$processor.elf" < /dev/null 2>&1 | tr -d '\r' | sed -n -e 's/.*squares:/squares:/' -e '/squares/,$p' > "$out/$processor.txt"
        if ! diff "$out/expected" "$out/$processor.txt"; then echo "$processor with $backend differs"; exit 1; fi
        echo "$processor with $backend works"
    done
done
