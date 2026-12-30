// Build and drop binary trees with 2 million nodes, 20 times.
import { Box } from "std/box";

struct Tree { left: Box<Tree> | null; right: Box<Tree> | null; }

function build(depth: u32): Tree {
    if (depth == 0) { return Tree { left: null, right: null }; }
    return Tree { left: Some(Box.new(build(depth - 1))), right: Some(Box.new(build(depth - 1))) };
}

function count(tree: &Tree): i64 {
    let total: i64 = 1;
    match (&tree.left) { Some(child) => { total += count(child.get()); }, None => {} }
    match (&tree.right) { Some(child) => { total += count(child.get()); }, None => {} }
    return total;
}

function main(): void {
    let total: i64 = 0;
    for (const _ of 0..20) { total += count(&build(20)); }
    println(total);
}
