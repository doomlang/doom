// Fields that can be null, and what a check proves about them.
import { Box, Rc } from "std/box.dm";
import { assertEqual } from "std/testing.dm";

struct Node { value: i32; next: Rc<Node> | null = null; name: String | null = null; }
struct Tree { value: i32; left: Box<Tree> | null = null; right: Box<Tree> | null = null; }

function nameLength(node: &Node): usize {
    if (node.name == null) { return 0; }
    return node.name.length;
}

function second(node: &Node): i32 {
    if (node.next != null && node.next.next != null) { return node.next.next.value; }
    return node.next != null ? node.next.value * 10 : -1;
}

function sum(tree: &Tree): i32 {
    let total = tree.value;
    if (tree.left != null) { total += sum(&tree.left); }
    if (tree.right != null) { total += sum(&tree.right); }
    return total;
}

test "a check covers the field in the rest of the block" {
    const last = Rc.new(Node { value: 3, name: `last` });
    const middle = Rc.new(Node { value: 2, next: last.share() });
    const first = Node { value: 1, next: middle.share() };
    assertEqual(nameLength(&last), 4);
    assertEqual(nameLength(&first), 0);
    assertEqual(second(&first), 3);
    assertEqual(second(&middle), 30);
    assertEqual(second(&last), -1);
    if (first.next != null) {
        assertEqual(first.next.value, 2);
        // Older code with `!` still works.
        assertEqual(first.next!.value, 2);
    }
}

test "trees" {
    const leaf = (value: i32) => Box.new(Tree { value });
    assertEqual(sum(& { value: 1, left: leaf(2), right: Box.new({ value: 3, left: leaf(4) }) }), 10);
}

test "a field that can change needs another check" {
    let node = Node { value: 1, name: `a` };
    if (node.name != null) { node.name = null; }
    assert(node.name == null);
}

function nameOf(node: &Node): (&String) | null { return &node.name; }
function nameToChange(node: &mut Node): (&mut String) | null { return &mut node.name; }

test "a reference to a missing value is a missing reference" {
    let node = Node { value: 1, name: `ab` };
    assertEqual(nameOf(&node)!.length, 2);
    nameToChange(&mut node)!.push("c");
    assertEqual(node.name.asRef().map((name) => name.length) ?? 0, 3);
    node.name = null;
    assert(nameOf(&node) == null && node.name.asMut() == null);
}
