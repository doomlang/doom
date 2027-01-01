// Turns pancakes. Small integers in an array, and many short loops.
import { args } from "std/process";

function fannkuch(n: usize): (i32, i32) {
    let first = Vector<usize>.new();
    for (const i of 0..n) { first.push(i); }
    let current = first.clone();
    let counts = Vector.filled(0 as usize, n);
    let (checksum, most, permutations) = (0, 0, 0);
    let r = n;
    while (true) {
        while (r != 1) { counts[r - 1] = r; r -= 1; }
        current.asMutSlice().copyFrom(&first);
        let flips = 0;
        let k = current[0];
        while (k != 0) {
            let (low, high) = (0 as usize, k);
            while (low < high) {
                const held = current[low];
                current[low] = current[high];
                current[high] = held;
                low += 1;
                high -= 1;
            }
            flips += 1;
            k = current[0];
        }
        if (flips > most) { most = flips; }
        checksum += permutations % 2 == 0 ? flips : -flips;
        while (true) {
            if (r == n) { return (checksum, most); }
            const front = first[0];
            for (const i of 0..r) { first[i] = first[i + 1]; }
            first[r] = front;
            counts[r] -= 1;
            if (counts[r] > 0) { break; }
            r += 1;
        }
        permutations += 1;
    }
}

function main(): void {
    // Without arguments this is 10, which the optimizer cannot know.
    const (checksum, most) = fannkuch(10 + args().length);
    println(`${checksum} ${most}`);
}
