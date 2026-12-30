// Primes computed while compiling, and a parallel sum at run time.
import { parallelMap } from "std/thread";

comptime const PRIMES: [u32; 100] = comptime {
    let found: [u32; 100] = [0; 100];
    let count: usize = 0;
    let candidate: u32 = 2;
    while (count < 100) {
        let isPrime = true;
        for (const known of found[..count]) { if (candidate % *known == 0) { isPrime = false; } }
        if (isPrime) {
            found[count] = candidate;
            count += 1;
        }
        candidate += 1;
    }
    found
};

function countPrimes(limit: u32): usize {
    let composite = Vector<bool>.new();
    composite.resize(limit as usize + 1, false);
    let count: usize = 0;
    for (const i of 2..limit as usize + 1) {
        if (composite[i]) { continue; }
        count += 1;
        let multiple = i * i;
        while (multiple <= limit as usize) {
            composite[multiple] = true;
            multiple += i;
        }
    }
    return count;
}

function main(): void {
    println(`the 100th prime is ${PRIMES[99]}`);
    const limits: []u32 = [1000, 10000, 100000, 1000000];
    const counts = parallelMap(limits, (limit) => countPrimes(*limit));
    for (const (limit, count) of limits.iterate().zip(counts.iterate())) { println(`${count} primes up to ${limit}`); }
}
