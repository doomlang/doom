// Sorts and searches numbers. Closures, iterators, and comparisons.
function main(): void {
    let seed: u64 = 7;
    let numbers = Vector<u64>.new();
    for (const _ of 0..1000000) {
        seed = seed ^ (seed << 13);
        seed = seed ^ (seed >> 7);
        seed = seed ^ (seed << 17);
        numbers.push(seed);
    }
    let total: u64 = 0;
    for (const round of 0..3 as u64) {
        let copy = numbers.clone();
        copy.asMutSlice().sortBy((left, right) => left.compare(right));
        total = total ^ copy[500000 + round as usize];
        total = total ^ copy.iterate().filter((value) => *value % 3 == round).map((value) => *value >> 20).sum();
    }
    println(total);
}
