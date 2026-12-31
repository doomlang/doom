// A map that keeps its keys in order.
//
// The entries are in blocks, which split when they are full. Lookups are
// binary searches, and changes move at most one block.
import { replace } from "./memory.dm";
import { VectorIterator } from "./vector.dm";

const BLOCK_LIMIT: usize = 128;

export struct SortedMap<K, V> {
    // None of the blocks is empty.
    private blocks: Vector<Vector<(K, V)>>;
    readonly length: usize;

    function new(): SortedMap<K, V> {
        return SortedMap { blocks: Vector.new(), length: 0 };
    }

    function isEmpty(self: &SortedMap<K, V>): bool {
        return self.length == 0;
    }

    // Block and index of the first entry that is not below a key.
    private function locate(self: &SortedMap<K, V>, key: &K): (usize, usize) {
        let (low, high) = (0 as usize, self.blocks.length);
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.blocks[middle].last()!.0.compare(key) < 0) { low = middle + 1; } else { high = middle; }
        }
        if (low == self.blocks.length) { return (low, 0); }
        const block = &self.blocks[low];
        let (from, to) = (0 as usize, block.length);
        while (from < to) {
            const middle = from + (to - from) / 2;
            if (block[middle].0.compare(key) < 0) { from = middle + 1; } else { to = middle; }
        }
        return (low, from);
    }

    private function holds(self: &SortedMap<K, V>, place: (usize, usize), key: &K): bool {
        return place.0 < self.blocks.length && self.blocks[place.0][place.1].0.compare(key) == 0;
    }

    // Add or replace an entry, also written as `map[key] = value;`. Returns the
    // value it replaces.
    function set(self: &mut SortedMap<K, V>, key: K, value: V): V | null {
        let (block, index) = self.locate(&key);
        if (self.holds((block, index), &key)) { return Some(replace(&mut self.blocks[block][index].1, value)); }
        self.length += 1;
        if (block == self.blocks.length) {
            // Above all keys: use the last block.
            if (block == 0 || self.blocks[block - 1].length >= BLOCK_LIMIT) {
                self.blocks.push(Vector.new());
            } else {
                block -= 1;
            }
            self.blocks[block].push((key, value));
            return null;
        }
        self.blocks[block].insert(index, (key, value));
        if (self.blocks[block].length > BLOCK_LIMIT) {
            let upper = Vector<(K, V)>.withCapacity(BLOCK_LIMIT);
            while (self.blocks[block].length > BLOCK_LIMIT / 2) { upper.push(self.blocks[block].pop()!); }
            upper.asMutSlice().reverse();
            self.blocks.insert(block + 1, upper);
        }
        return null;
    }

    function get(self: &SortedMap<K, V>, key: &K): (&V) | null {
        const place = self.locate(key);
        return self.holds(place, key) ? Some(&self.blocks[place.0][place.1].1) : null;
    }

    function getMut(self: &mut SortedMap<K, V>, key: &K): (&mut V) | null {
        const place = self.locate(key);
        return self.holds(place, key) ? Some(&mut self.blocks[place.0][place.1].1) : null;
    }

    // The value of a key that has to be there, also written as `map[&key]`.
    @caller
    function at(self: &SortedMap<K, V>, key: &K): &V {
        return self.get(key) ?? panic("the map has no such key");
    }

    @caller
    function atMut(self: &mut SortedMap<K, V>, key: &K): &mut V {
        return self.getMut(key) ?? panic("the map has no such key");
    }

    function has(self: &SortedMap<K, V>, key: &K): bool {
        return self.holds(self.locate(key), key);
    }

    function remove(self: &mut SortedMap<K, V>, key: &K): V | null {
        const place = self.locate(key);
        if (!self.holds(place, key)) { return null; }
        const (_, value) = self.take(place.0, place.1);
        return Some(value);
    }

    private function take(self: &mut SortedMap<K, V>, block: usize, index: usize): (K, V) {
        self.length -= 1;
        const entry = self.blocks[block].removeAt(index);
        if (self.blocks[block].isEmpty()) { self.blocks.removeAt(block); }
        return entry;
    }

    // The entry with the lowest key.
    function first(self: &SortedMap<K, V>): (&K, &V) | null {
        return self.iterate().next();
    }

    // The entry with the highest key.
    function last(self: &SortedMap<K, V>): (&K, &V) | null {
        if (self.length == 0) { return null; }
        const entry = self.blocks.last()!.last()!;
        return Some((&entry.0, &entry.1));
    }

    // Remove the entry with the lowest key.
    function popFirst(self: &mut SortedMap<K, V>): (K, V) | null {
        return self.length == 0 ? null : Some(self.take(0, 0));
    }

    // Remove the entry with the highest key.
    function popLast(self: &mut SortedMap<K, V>): (K, V) | null {
        if (self.length == 0) { return null; }
        const block = self.blocks.length - 1;
        return Some(self.take(block, self.blocks[block].length - 1));
    }

    function clear(self: &mut SortedMap<K, V>): void {
        self.blocks.clear();
        self.length = 0;
    }

    // All entries in the order of their keys.
    function iterate(self: &SortedMap<K, V>): SortedEntries<K, V> {
        return SortedEntries { map: self, block: 0, index: 0 };
    }

    // Consume the map and yield its keys and values in the order of the keys.
    function intoIterator(self: SortedMap<K, V>): SortedElements<K, V> {
        return SortedElements<K, V> { blocks: self.blocks.intoIterator(), block: Vector<(K, V)>.new().intoIterator() };
    }

    // The entries from a key on. Use `takeWhile` for an upper end.
    function from(self: &SortedMap<K, V>, key: &K): SortedEntries<K, V> {
        const (block, index) = self.locate(key);
        return SortedEntries { map: self, block: block, index: index };
    }
}

extend<K extends Display, V extends Display> SortedMap<K, V> implements Display {
    function format(self: &SortedMap<K, V>, out: &mut String): void {
        out.push("{");
        let count = 0;
        for (const (key, value) of self) {
            if (count > 0) { out.push(", "); }
            count += 1;
            out.push(`${key}: ${value}`);
        }
        out.push("}");
    }
}

export struct SortedElements<K, V> implements Iterator<(K, V)> {
    private blocks: VectorIterator<Vector<(K, V)>>;
    private block: VectorIterator<(K, V)>;

    function next(self: &mut SortedElements<K, V>): (K, V) | null {
        while (true) {
            const entry = self.block.next();
            if (entry.isSome()) { return entry; }
            const block = self.blocks.next();
            if (block.isNone()) { return null; }
            self.block = block!.intoIterator();
        }
    }
}

export struct SortedEntries<K, V> implements Iterator<(&K, &V)> {
    private map: &SortedMap<K, V>;
    private block: usize;
    private index: usize;

    function next(self: &mut SortedEntries<K, V>): (&K, &V) | null {
        if (self.block >= self.map.blocks.length) { return null; }
        const block = &self.map.blocks[self.block];
        const entry = &block[self.index];
        self.index += 1;
        if (self.index == block.length) {
            self.block += 1;
            self.index = 0;
        }
        return Some((&entry.0, &entry.1));
    }
}
