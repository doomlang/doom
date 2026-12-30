// Build and drop binary trees with 2 million nodes, 20 times.
struct Tree { left: Option<Box<Tree>>, right: Option<Box<Tree>> }

fn build(depth: u32) -> Tree {
    if depth == 0 { return Tree { left: None, right: None }; }
    Tree { left: Some(Box::new(build(depth - 1))), right: Some(Box::new(build(depth - 1))) }
}

fn count(tree: &Tree) -> i64 {
    let mut total = 1;
    if let Some(child) = &tree.left { total += count(child); }
    if let Some(child) = &tree.right { total += count(child); }
    total
}

fn main() {
    let mut total = 0;
    for _ in 0..20 { total += count(&build(20)); }
    println!("{total}");
}
