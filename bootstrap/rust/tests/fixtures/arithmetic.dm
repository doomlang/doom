function main(): i32 {
    const product: i32 = 2 + 3 * 4;
    let branch = 0;
    if (product < 14) {
        branch = 1;
    } else if (product == 14) {
        branch = 42;
    } else {
        branch = 2;
    }
    return branch;
}
