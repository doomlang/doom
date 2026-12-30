// Count 20 million numbers in a map with a million entries.
function main(): void {
    let counts = Map<u64, u64>.new();
    let state: u64 = 1;
    for (const _ of 0..20000000) {
        state = state.wrappingMul(6364136223846793005).wrappingAdd(1442695040888963407);
        *counts.getOrSet((state >> 33) % 1000000, 0) += 1;
    }
    let most: u64 = 0;
    for (const (_, count) of &counts) { most = most.max(*count); }
    println(`${counts.length} ${most}`);
}
