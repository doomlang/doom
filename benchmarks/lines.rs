// Write 5 million lines, split them into words, and add up the numbers.
use std::fmt::Write;
fn main() {
    let mut o = String::new();
    for i in 0..5000000i32 {
        write!(o, "item {} has value {}\n", i, i * 7).unwrap();
    }
    let mut t = 0usize;
    let mut s = 0u64;
    for l in o.lines() {
        for w in l.split(' ') {
            t += 1;
            s += w.parse::<u64>().unwrap_or(0);
        }
    }
    println!("{} {} {}", o.len(), t, s);
}
