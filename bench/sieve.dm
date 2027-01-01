// Finds prime numbers. Bytes in a large vector.
function main(): void {
    const limit: usize = 20000000;
    let total: usize = 0;
    for (const _ of 0..3) {
        let isComposite = Vector.filled(false, limit + 1);
        for (let i: usize = 2; i * i <= limit; i += 1) {
            if (isComposite[i]) { continue; }
            for (let j = i * i; j <= limit; j += i) { isComposite[j] = true; }
        }
        for (const i of 2..limit + 1) { if (!isComposite[i]) { total += 1; } }
    }
    println(total);
}
