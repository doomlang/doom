import { yieldNow } from "std/async";

// Waits are rare, and most of the time goes into ordinary code.
async function sumOf(list: &Vector<i64>, rounds: usize): i64 {
    let total: i64 = 0;
    for (const round of 0..rounds) {
        for (const i of 0..list.length) { total += list[i] ^ round as i64; }
        await yieldNow();
    }
    return total;
}

async function step(value: u64): u64 {
    if (value % 64 == 0) { await yieldNow(); }
    return value.wrappingMul(6364136223846793005).wrappingAdd(1);
}

// Most calls finish without waiting.
async function chain(count: usize): u64 {
    let value: u64 = 1;
    for (const _ of 0..count) { value = await step(value); }
    return value;
}

async function main(): void {
    let list = Vector<i64>.new();
    for (const i of 0..1000) { list.push(i); }
    println(`${await sumOf(&list, 100000)}`);
    println(`${await chain(2000000)}`);
}
