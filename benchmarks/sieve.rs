// Primes up to 50 million.
fn main() {
    let limit: usize = 50_000_000;
    let mut composite = vec![false; limit + 1];
    let mut count = 0;
    for i in 2..=limit {
        if composite[i] { continue; }
        count += 1;
        let mut multiple = i * i;
        while multiple <= limit {
            composite[multiple] = true;
            multiple += i;
        }
    }
    println!("{count}");
}
