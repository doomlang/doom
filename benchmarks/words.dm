// Count the words of a text with 5 million words and sort them.
function main(): void {
    let state: u64 = 1;
    let text = String.new();
    for (const _ of 0..5000000) {
        state = state * 48271 % 2147483647;
        // Small numbers are more frequent.
        const limit = state / 200000 % 200000 + 1;
        text.push(`w${state % limit} `);
    }
    let counts = Map<str, i64>.new();
    for (const word of text.split(" ")) {
        match (counts.getMut(word)) {
            Some(count) => { *count += 1; },
            None => { counts.set(word, 1); },
        }
    }
    let list = Vector<(str, i64)>.new();
    for (const (word, count) of &counts) { list.push((*word, *count)); }
    list.sortBy((a, b) => a.1 != b.1 ? b.1.compare(&a.1) : a.0.compare(&b.0));
    println(list.length);
    for (const (word, count) of list.asSlice()[..5]) { println(`${word} ${count}`); }
}
