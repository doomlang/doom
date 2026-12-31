// Fields that a check does not cover, because they could change.
import { Cell } from "std/box";

struct Item { name: String | null; }
struct Lazy { cell: Cell<i32>; item: Item; }
extend Lazy implements Holder<Item> { function get(self: &Lazy): &Item { return &self.item; } }

function changing(item: &mut Item): usize {
    if (item.name == null) { return 0; }
    return item.name.length; //! has no field 'length', check it for null first
}

function own(lazy: &Lazy): usize {
    if (lazy.name == null) { return 0; }
    return lazy.name.length; //! has no field 'length', check it for null first
}

function other(left: &Item, right: &Item): usize {
    if (left.name == null) { return 0; }
    return right.name.length; //! has no field 'length', check it for null first
}

function shadowed(item: &Item, items: []Item): usize {
    if (item.name == null) { return 0; }
    for (const item of items) { return item.name.length; } //! has no field 'length', check it for null first
    return item.name.length;
}

function moved(item: &Item): usize {
    return item.name.map((name) => name.length) ?? 0; //! call 'asRef()' to use what is inside
}

function main(): void {}
