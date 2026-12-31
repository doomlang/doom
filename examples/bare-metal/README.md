# DOOM without an operating system

This example boots on an emulated RISC-V computer and prints text over its
serial port. There is no operating system and no C library below it.

You need [QEMU](https://www.qemu.org) and a C compiler that can target RISC-V.
[Zig](https://ziglang.org) contains one, with a linker:

```sh
doom build main.dm --freestanding --release \
    --target riscv64-freestanding-none --cc "zig cc" --cflag -mcmodel=medany \
    --link start.S --link -Wl,-T,link.ld -o kernel.elf
qemu-system-riscv64 -machine virt -bios none -nographic -kernel kernel.elf
```

```text
Hello from bare metal!
squares: [1, 4, 9, 16, 25]
```

Press Ctrl+A and then X to leave QEMU.

## How it works

`--freestanding` leaves out everything that needs an operating system. Your
program fills the gaps:

- `doom_panic` is called when a check fails. You always need it.
- `doom_rt_allocate`, `doom_rt_reallocate`, and `doom_rt_release` manage the
  heap. You need them when you use `Vector`, `String`, or anything else that
  allocates.
- An entry point sets up a stack and calls `doom_initialize` once, which gives
  global variables their values.

[start.S](start.S) is the entry point, [link.ld](link.ld) says where things go
in memory, and [main.dm](main.dm) has the rest.
