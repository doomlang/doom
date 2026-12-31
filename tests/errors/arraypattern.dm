function lists(values: []i32, pair: [i32; 2], names: Vector<String>): void {
    const [a, b] = values; //! []i32 can have any length, compare it with 'is' or 'match'
    const [c, ..] = names; //! Vector<String> can have any length
    const [d, e, f] = pair; //! this pattern does not match [i32; 2]
    const [g, .., h] = 5; //! this pattern does not match i32
    println(a + b + d + e + f + g + h);
    println(c);
}
