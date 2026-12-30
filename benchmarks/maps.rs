// Count 20 million numbers in a map with a million entries.
use std::collections::HashMap;
fn main() {
    let mut c: HashMap<u64, u64> = HashMap::new();
    let mut s: u64 = 1;
    for _ in 0..20000000 {
        s = s
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        *c.entry((s >> 33) % 1000000).or_insert(0) += 1;
    }
    println!("{} {}", c.len(), c.values().max().unwrap());
}
