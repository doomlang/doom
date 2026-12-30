// Sort 10 million numbers.
fn main() {
    let mut v: Vec<u64> = Vec::new();
    let mut s: u64 = 1;
    for _ in 0..10000000 {
        s = s
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        v.push(s >> 20);
    }
    v.sort_unstable();
    println!("{} {}", v[0], v[5000000]);
}
