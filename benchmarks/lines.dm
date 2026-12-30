// Write 5 million lines, split them into words, and add up the numbers.
function main(): void {
    let out = String.new();
    for (const i of 0..5000000) { out.push(`item ${i} has value ${i * 7}\n`); }
    let total: usize = 0;
    let sum: u64 = 0;
    for (const line of out.lines()) {
        for (const word of line.split(" ")) { total += 1; sum += word.parseU64() ?? 0; }
    }
    println(`${out.length} ${total} ${sum}`);
}
