struct Pair {
    left: i32;
    right: i64;
}

struct Row {
    a: i32;
    b: i32;
    c: i32;
    d: i32;
    e: i32;
    f: i32;
    g: i32;
    h: i32;
    i: i32;
}

function makePair(left: i32, right: i64): Pair {
    return Pair { right: right, left: left };
}

function makeRow(last: i32): Row {
    return Row { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: last };
}

function sum(pair: Pair): i32 {
    return pair.left + (pair.right as i32);
}

function main(): i32 {
    let source = makePair(30, 12);
    let copy: Pair = source;
    source.left = 0;
    const row = makeRow(source.left);
    return sum(copy) + row.i;
}
