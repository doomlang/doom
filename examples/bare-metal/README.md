# Bare metal

A program without an operating system or C library for the `virt` machine of
QEMU's RISC-V emulator.

`--freestanding` leaves out the hosted runtime. The program provides:

- `doom_panic`, which reports failed checks. This one is always required.
- `doom_rt_allocate`, `doom_rt_reallocate`, and `doom_rt_release` when it uses
  the heap, for example through `Vector` or `String`.
- An entry point that sets up a stack and calls `doom_initialize` once, which
  computes the global variables.

Build it with any C compiler for the target. Zig ships one with a linker:

```sh
doom build main.dm --freestanding --release \
    --target riscv64-freestanding-none --cc "zig cc" --cflag -mcmodel=medany \
    --link start.S --link -Wl,-T,link.ld -o kernel.elf
qemu-system-riscv64 -machine virt -bios none -nographic -kernel kernel.elf
```

It prints:

```text
Hello from bare metal!
squares: [1, 4, 9, 16, 25]
```
