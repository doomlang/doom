// Primes up to 50 million.
function main(): void {
    const limit: usize = 50000000;
    let composite = Vector<bool>.new();
    composite.resize(limit + 1, false);
    let count = 0;
    for (const i of 2..limit + 1) {
        if (composite[i]) { continue; }
        count += 1;
        let multiple = i * i;
        while (multiple <= limit) {
            composite[multiple] = true;
            multiple += i;
        }
    }
    println(count);
}
