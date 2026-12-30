// Sort 10 million numbers.
function main(): void {
    let items = Vector<u64>.new();
    let state: u64 = 1;
    for (const _ of 0..10000000) {
        state = state.wrappingMul(6364136223846793005).wrappingAdd(1442695040888963407);
        items.push(state >> 20);
    }
    items.sort();
    println(`${items[0]} ${items[5000000]}`);
}
