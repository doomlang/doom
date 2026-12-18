export struct Pair {
    left: i32;
    right: i32;
}

export function swap(pair: Pair): Pair {
    return Pair { left: pair.right, right: pair.left };
}
