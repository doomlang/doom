// Methods the compiler writes for declared interfaces.
import { Box } from "std/box";
import { Set } from "std/set";

struct Point implements Clone, Display, Equal, Ordered, Hashable {
    x: i32;
    y: i32;
}

struct Pair<A, B> implements Clone, Display, Equal, Ordered {
    first: A;
    second: B;
}

enum Tree implements Clone, Display, Equal, Ordered, Hashable {
    Leaf,
    Value(number: i32, label: String),
    Branch(left: Box<Tree>),
}

struct Empty implements Clone, Display, Equal, Ordered, Hashable {}

struct Mixed implements Clone, Equal {
    items: Vector<String>;
    names: Map<String, Vector<i32>>;
    pair: (String, i32);
    maybe: String | null;

    // Methods written by hand win.
    function equals(self: &Mixed, other: &Mixed): bool {
        return self.items.length == other.items.length;
    }
}

extend Box<Tree> implements Ordered, Hashable {
    function compare(self: &Box<Tree>, other: &Box<Tree>): i32 { return self.get().compare(other.get()); }
    function hash(self: &Box<Tree>, seed: u64): u64 { return self.get().hash(seed); }
}

test "structs" {
    const a = Point { x: 1, y: 2 };
    const b = Point { x: 1, y: 3 };
    assert(a == a.clone() && a != b && a < b && b >= a, "comparison");
    assert(`${a}` == "Point { x: 1, y: 2 }", `${a}`);
    let seen = Set<Point>.new();
    seen.add(a);
    assert(seen.has(&Point { x: 1, y: 2 }) && !seen.has(&b) && a.hash(1) != b.hash(1) && a.hash(1) != a.hash(2), "hashing");
    assert(Empty {} == Empty {} && `${Empty {}}` == "Empty", "empty");
}

test "generic structs" {
    const a = Pair { first: String.from("k"), second: 1.5 };
    let b = a.clone();
    assert(a == b && `${a}` == "Pair { first: k, second: 1.5 }", `${a}`);
    b.first.push("z");
    assert(a != b && a < b, "independent copies");
}

test "enums" {
    const leaf = Tree.Leaf;
    const value = Tree.Value(3, String.from("three"));
    const branch = Tree.Branch(Box.new(value.clone()));
    assert(leaf < value && value < branch && branch == branch.clone() && leaf != value, "comparison");
    assert(value < Tree.Value(3, String.from("throw")) && value < Tree.Value(4, String.new()), "payload order");
    assert(`${branch} ${leaf}` == "Branch(Value(3, three)) Leaf", `${branch} ${leaf}`);
    assert(branch.hash(1) == branch.clone().hash(1) && leaf.hash(1) != value.hash(1), "hashing");
}

test "deep copies" {
    let a = Mixed { items: Vector.new(), names: Map.new(), pair: (String.from("p"), 1), maybe: String.from("m") };
    a.items.push(String.from("one"));
    let numbers = Vector<i32>.new();
    numbers.push(7);
    a.names.set(String.from("n"), numbers);
    const b = a.clone();
    a.items[0].push("!");
    a.names.getMut("n")!.push(8);
    assert(b.items[0] == "one" && b.names.get("n")!.length == 1 && b.pair.0 == "p" && b.maybe == "m", "copies");
    assert(copyOf(&b.pair).1 == 1 && a == b, "copyOf and own methods");
}

enum Outcome<T> implements Equal, Ordered, Hashable, Clone, Display { Done(value: T), Left(count: i32) }

test "derived methods for values without a type" {
    const done: Outcome<void> = Done();
    assert(done == Done() && done != Left(1) && done < Left(1));
    assert(done.hash(3) == done.clone().hash(3));
    assert(`${done} ${Outcome<void>.Left(2)}` == "Done() Left(2)");
    const saved: Result<void, String> = Ok();
    assert(saved == Ok() && saved.clone() != Err(`full`));
}
