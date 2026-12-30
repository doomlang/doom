// The graphics card that runs kernels.
//
// A kernel is a function that is called once for every index below a count.
// `kernel.dispatch(count, ...)` makes all calls. Threads start with them, and
// a graphics card does the rest once that is faster, if OpenCL supports one.
// The calls run at the same time and in any order, so two of them should only
// change the same element through `Atomic`.
//
// `DOOM_GPU=off` only uses threads, and `DOOM_GPU=require` stops the program
// with the reason when a graphics card cannot run a kernel.

extern "C" {
    function doom_rt_graphics_card(out: *mut u8, size: usize): i64;
}

// The name of the graphics card, or null when kernels run with threads.
export function graphicsCard(): String | null {
    let bytes: [u8; 256] = [0; 256];
    const length = unsafe { doom_rt_graphics_card(&mut bytes[0], 256) } as usize;
    return length == 0 ? null : String.fromUtf8(&bytes[..length]);
}

test "the name of the graphics card has text" {
    const name = graphicsCard();
    assert(name == null || !name!.isEmpty());
}
