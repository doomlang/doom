// A program without a system that tools/bare-metal.sh starts on emulated
// computers. The files with assembly make the processor ready and provide
// `put` and `shutdown`.
extern "C" {
    function put(value: u8): void;
    function shutdown(): never;
    function memcpy(to: *mut void, from: *const void, count: usize): *mut void;
}

function write(text: str): void {
    for (const byte of text.bytes()) { unsafe { put(*byte); } }
}

export extern "C" function doom_panic(message: *const u8, length: usize, place: *const u8): void {
    write("panic: ");
    for (const i of 0..length) { unsafe { put(message[i]); } }
    let at: usize = 0;
    write(" at ");
    while (unsafe { place[at] } != 0) {
        unsafe { put(place[at]); }
        at += 1;
    }
    write("\n");
    unsafe { shutdown(); }
}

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

export extern "C" function kernel(): void {
    let squares = Vector<u32>.new();
    for (const i of 1..6 as u32) { squares.push(i * i); }
    write(&`squares: ${squares}\n`);
    const big = squares.length as u128 * 1000000000000000 * 1000000000000;
    write(&`wide: ${big * 3 - 1} ${big as f64 as u128}\n`);
    let names = Map<String, i32>.new();
    names.set(`one`, 1);
    names.set(`two`, 2);
    write(&`names: ${names.get("two")} ${names.get("three")}\n`);
    const text = `-${"kernel"}-`;
    write(&`text: ${text[1..7] == "kernel"} ${text[1..8] == "kernels"}\n`);
    const list: []u32 = squares;
    write(&`${list[squares.length + 2]}\n`);
}
