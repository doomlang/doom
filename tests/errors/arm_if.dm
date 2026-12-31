function main() {
    const sign = match (3) { 0 => 1, _ => if (true) { 2 } }; //! expected i32, found void
    println(sign);
}
