// Sort 5 million pairs by their first number and keep the order of equal ones.
function main(): void {
    let items = Vector<(u64, u64)>.new();
    let state: u64 = 1;
    for (const i of 0 as u64..5000000) {
        state = state.wrappingMul(6364136223846793005).wrappingAdd(1442695040888963407);
        items.push((state >> 20, i));
    }
    items.sortBy((a, b) => a.0.compare(&b.0));
    println(`${items[0].0} ${items[2500000].0}`);
}
