function sum(n: i32): i32 {
    let index = 0;
    let total = 0;
    while (index < n) {
        total = total + index;
        index = index + 1;
    }
    return total;
}

function main(): i32 {
    return sum(11);
}
