// Count the words of a text with 5 million words and sort them.
use std::collections::HashMap;
use std::fmt::Write;

fn main() {
    let mut state: u64 = 1;
    let mut text = String::new();
    for _ in 0..5000000 {
        state = state * 48271 % 2147483647;
        // Small numbers are more frequent.
        let limit = state / 200000 % 200000 + 1;
        write!(text, "w{} ", state % limit).unwrap();
    }
    let mut counts: HashMap<&str, i64> = HashMap::new();
    for word in text.split(' ') { *counts.entry(word).or_insert(0) += 1; }
    let mut list: Vec<(&str, i64)> = counts.into_iter().collect();
    list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    println!("{}", list.len());
    for (word, count) in &list[..5] { println!("{word} {count}"); }
}
