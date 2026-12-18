struct Pair {
    left: i32;
    right: i64;
}

function sum(pair: Pair): i32 {
    return pair.left + (pair.right as i32);
}

function main(): i32 {
    let source = Pair { right: 12, left: 30 };
    let copy: Pair = source;
    source.left = 0;
    return sum(copy) + source.left;
}
