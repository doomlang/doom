// Builds and forgets trees. Recursion, allocation, and optional values.
import { Box } from "std/box";

struct Tree { left: Box<Tree> | null; right: Box<Tree> | null; }

function grow(depth: i32): Tree {
    if (depth == 0) { return Tree { left: null, right: null }; }
    return Tree { left: Box.new(grow(depth - 1)), right: Box.new(grow(depth - 1)) };
}

function count(tree: &Tree): i32 {
    let total = 1;
    if (&tree.left is Some(left)) { total += count(left.get()); }
    if (&tree.right is Some(right)) { total += count(right.get()); }
    return total;
}

function main(): void {
    let total: i64 = 0;
    for (const _ of 0..60) { total += count(&grow(16)) as i64; }
    println(total);
}
