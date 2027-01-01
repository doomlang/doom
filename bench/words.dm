// Counts words. Text, hashes, and many small allocations.
import { Map } from "std/map";

function main(): void {
    let seed: u64 = 42;
    let text = String.new();
    for (const _ of 0..400000) {
        seed = seed.wrappingMul(6364136223846793005).wrappingAdd(1442695040888963407);
        text.push(`w${(seed >> 40) % 30000} `);
    }
    let total: usize = 0;
    for (const _ of 0..5) {
        let counts = Map<String, i64>.new();
        for (const word of text.split(" ")) {
            if (word.isEmpty()) { continue; }
            * counts.getOrSet(word.toString(), 0) += 1;
        }
        let list = counts.iterate().map((entry) => (entry.0.clone(), *entry.1)).collect();
        list.asMutSlice().sortBy((left, right) => left.0.compare(&right.0));
        total += list.length + list[0].0.length;
    }
    println(total);
}
