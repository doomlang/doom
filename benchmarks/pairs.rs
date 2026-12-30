// Sort 5 million pairs by their first number and keep the order of equal ones.
fn main() {
    let mut v: Vec<(u64, u64)> = Vec::new();
    let mut s: u64 = 1;
    for i in 0..5000000 {
        s = s
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        v.push((s >> 20, i));
    }
    v.sort_by(|a, b| a.0.cmp(&b.0));
    println!("{} {}", v[0].0, v[2500000].0);
}
