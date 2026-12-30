// Hash sets that keep the order of insertion.
import { Map, MapKeys } from "./map.dm";

// A hash set that iterates in insertion order.
export struct Set<T> implements Clone {
    private items: Map<T, bool>;

    function new(): Set<T> {
        return Set<T> { items: Map.new() };
    }

    // Copy the elements of a slice.
    function from(items: []T): Set<T> {
        let set = Set<T>.new();
        for (const item of items) { set.add(*item); }
        return set;
    }

    function size(self: &Set<T>): usize {
        return self.items.length;
    }

    function isEmpty(self: &Set<T>): bool {
        return self.items.length == 0;
    }

    // Insert a value and return whether it was new.
    function add(self: &mut Set<T>, value: T): bool {
        return self.items.set(value, true) == null;
    }

    function has<Q>(self: &Set<T>, value: Q): bool {
        return self.items.has(value);
    }

    // Remove a value and return whether it was present.
    function remove<Q>(self: &mut Set<T>, value: Q): bool {
        return self.items.remove(value) != null;
    }

    function clear(self: &mut Set<T>): void {
        self.items.clear();
    }

    function iterate(self: &Set<T>): MapKeys<T, bool> {
        return self.items.keys();
    }

    function isSubsetOf(self: &Set<T>, other: &Set<T>): bool {
        for (const item of self.iterate()) {
            if (!other.has(item)) { return false; }
        }
        return true;
    }
}

extend<T extends Copy> Set<T> {
    function union(self: &Set<T>, other: &Set<T>): Set<T> {
        let out = Set<T>.new();
        for (const item of self.iterate()) { out.add(*item); }
        for (const item of other.iterate()) { out.add(*item); }
        return out;
    }

    function intersection(self: &Set<T>, other: &Set<T>): Set<T> {
        let out = Set<T>.new();
        for (const item of self.iterate()) { if (other.has(item)) { out.add(*item); } }
        return out;
    }

    function difference(self: &Set<T>, other: &Set<T>): Set<T> {
        let out = Set<T>.new();
        for (const item of self.iterate()) { if (!other.has(item)) { out.add(*item); } }
        return out;
    }
}

extend<T> Set<T> implements Equal {
    function equals(self: &Set<T>, other: &Set<T>): bool {
        return self.size() == other.size() && self.isSubsetOf(other);
    }
}

extend<T extends Display> Set<T> implements Display {
    function format(self: &Set<T>, out: &mut String): void {
        out.push("{");
        let first = true;
        for (const item of self.iterate()) {
            if (!first) { out.push(", "); }
            first = false;
            item.format(out);
        }
        out.push("}");
    }
}
