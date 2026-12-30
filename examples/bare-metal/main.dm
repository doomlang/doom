// Runs on the "virt" machine of qemu-system-riscv64 without an operating
// system. See README.md in this directory.
import { volatileWrite } from "std/core/intrinsics";

const SERIAL: usize = 0x10000000;
const POWER: usize = 0x100000;

function write(text: str): void {
    for (const byte of text.bytes()) { unsafe { volatileWrite(SERIAL as *mut u8, *byte); } }
}

function powerOff(success: bool): never {
    unsafe { volatileWrite(POWER as *mut u32, success ? 0x5555 : 0x13333); }
    while (true) {}
}

// Required: reports failed checks such as an index out of bounds.
export extern "C" function doom_panic(message: *const u8, length: usize, place: *const u8): void {
    write("panic: ");
    for (const i of 0..length) { unsafe { volatileWrite(SERIAL as *mut u8, message[i]); } }
    let at: usize = 0;
    write("\n  at ");
    while (unsafe { place[at] } != 0) {
        unsafe { volatileWrite(SERIAL as *mut u8, place[at]); }
        at += 1;
    }
    write("\n");
    powerOff(false);
}

// Optional: the heap. This one hands out memory and never takes it back.
let heap: [u8; 65536] = [0; 65536];
let used: usize = 0;

export extern "C" function doom_rt_allocate(size: usize, align: usize): *mut void {
    unsafe {
        const base = &heap[0] as *const u8 as usize;
        const start = (base + used + align - 1) & ~(align - 1);
        if (start + size > base + heap.length) { return 0 as *mut void; }
        used = start + size - base;
        return start as *mut void;
    }
}

export extern "C" function doom_rt_reallocate(place: *mut void, oldSize: usize, size: usize, align: usize): *mut void {
    const next = doom_rt_allocate(size, align);
    if (next as usize != 0) { unsafe { memcpy(next, place, oldSize.min(size)); } }
    return next;
}

export extern "C" function doom_rt_release(_place: *mut void, _size: usize, _align: usize): void {}

extern "C" {
    function memcpy(to: *mut void, from: *const void, count: usize): *mut void;
}

// Called by start.S once the stack is ready.
export extern "C" function kernel(): void {
    write("Hello from bare metal!\n");
    let squares = Vector<u32>.new();
    for (const i of 1..6 as u32) { squares.push(i * i); }
    write(&`squares: ${squares}\n`);
    powerOff(true);
}
