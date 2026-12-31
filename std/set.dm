// Hash sets that keep the order of insertion.
import { Map, MapEntries, MapKeys } from "./map.dm";

// A hash set that iterates in insertion order.
export struct Set<T> implements Clone {
    private items: Map<T, bool>;
    readonly length: usize;

    function new(): Set<T> {
        return Set<T> { items: Map.new(), length: 0 };
    }

    // Copy the elements of a slice.
    function from(items: []T): Set<T> {
        let set = Set<T>.new();
        for (const item of items) { set.add(*item); }
        return set;
    }

    function isEmpty(self: &Set<T>): bool {
        return self.length == 0;
    }

    // Insert a value and return whether it was new.
    function add(self: &mut Set<T>, value: T): bool {
        const isNew = self.items.set(value, true) == null;
        self.length = self.items.length;
        return isNew;
    }

    function has<Q = T>(self: &Set<T>, value: Q): bool {
        return self.items.has(value);
    }

    // Remove a value and return whether it was present.
    function remove<Q = T>(self: &mut Set<T>, value: Q): bool {
        const isFound = self.items.remove(value) != null;
        self.length = self.items.length;
        return isFound;
    }

    function clear(self: &mut Set<T>): void {
        self.items.clear();
        self.length = 0;
    }

    function iterate(self: &Set<T>): MapKeys<T, bool> {
        return self.items.keys();
    }

    // Consume the set and yield its elements in insertion order.
    function intoIterator(self: Set<T>): SetElements<T> {
        return SetElements<T> { entries: self.items.intoIterator() };
    }

    function isSubsetOf(self: &Set<T>, other: &Set<T>): bool {
        for (const item of self.iterate()) {
            if (!other.has(item)) { return false; }
        }
        return true;
    }
}

export struct SetElements<T> implements Iterator<T> {
    private entries: MapEntries<T, bool>;

    function next(self: &mut SetElements<T>): T | null {
        const entry = self.entries.next();
        if (entry.isNone()) { return null; }
        const (element, _) = entry!;
        return Some(element);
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
        return self.length == other.length && self.isSubsetOf(other);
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
