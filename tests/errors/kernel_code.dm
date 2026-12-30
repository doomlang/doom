// Kernels whose code does not fit graphics cards.
import { Atomic } from "std/sync";

let counter = 0;

kernel heap(index: usize, out: []mut usize): void {
    let list = Vector<usize>.new(); //! kernels cannot run this, it uses Vector<usize>, which needs the heap
    list.push(index);
    out[index] = list.length;
}

kernel global(index: usize, out: []mut i32): void {
    out[index] = unsafe { counter }; //! kernels cannot run this, it uses a global variable
}

function countdown(n: usize): usize {
    return n == 0 ? 0 : countdown(n - 1); //! kernels cannot run this, it calls a function that calls itself
}

kernel recursive(index: usize, out: []mut usize): void {
    out[index] = countdown(index);
}

kernel prints(index: usize): void {
    println(index); //! kernels cannot run 'println', it uses String, which needs the heap
}

kernel wide(index: usize, counts: []Atomic<u64>): void {
    counts[0].add(index as u64); //! it uses 'atomicAdd' of u64
}

kernel starts(index: usize, out: []mut usize): void {
    heap.dispatch(2, out); //! kernels cannot run this, it starts another kernel
}

kernel points(index: usize, out: []mut usize): void {
    const list = [index, 2, 3];
    const part = &list[1..]; //! kernels cannot run this, it makes a slice of a local value
    out[index] = part[0];
}
