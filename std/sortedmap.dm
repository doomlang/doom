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
    private function locate<Q>(self: &SortedMap<K, V>, key: &Q): (usize, usize) {
        let (low, high) = (0 as usize, self.blocks.length);
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.blocks[middle].last()!.0 < *key) { low = middle + 1; } else { high = middle; }
        }
        if (low == self.blocks.length) { return (low, 0); }
        const block = &self.blocks[low];
        let (from, to) = (0 as usize, block.length);
        while (from < to) {
            const middle = from + (to - from) / 2;
            if (block[middle].0 < *key) { from = middle + 1; } else { to = middle; }
        }
        return (low, from);
    }

    // Whether the entry that `locate` found has the key.
    private function holds<Q>(self: &SortedMap<K, V>, place: (usize, usize), key: &Q): bool {
        return place.0 < self.blocks.length && self.blocks[place.0][place.1].0 <= *key;
    }

    // Add or replace an entry, also written as `map[key] = value;`. Returns the
    // value it replaces.
    function set(self: &mut SortedMap<K, V>, key: K, value: V): V | null {
        const (block, index) = self.locate(&key);
        if (self.holds((block, index), &key)) { return Some(replace(&mut self.blocks[block][index].1, value)); }
        const _ = self.insert(block, index, key, value);
        return null;
    }

    // The value of a key, after inserting the given one if there is none.
    //
    //     *counts.getOrSet(word, 0) += 1;
    function getOrSet(self: &mut SortedMap<K, V>, key: K, value: V): &mut V {
        let (block, index) = self.locate(&key);
        if (!self.holds((block, index), &key)) { (block, index) = self.insert(block, index, key, value); }
        return &mut self.blocks[block][index].1;
    }

    // Add an entry before another one, and return where it is.
    private function insert(self: &mut SortedMap<K, V>, before: usize, index: usize, key: K, value: V): (usize, usize) {
        let block = before;
        self.length += 1;
        if (block == self.blocks.length) {
            // Above all keys: use the last block.
            if (block == 0 || self.blocks[block - 1].length >= BLOCK_LIMIT) {
                self.blocks.push(Vector.new());
            } else {
                block -= 1;
            }
            self.blocks[block].push((key, value));
            return (block, self.blocks[block].length - 1);
        }
        self.blocks[block].insert(index, (key, value));
        if (self.blocks[block].length <= BLOCK_LIMIT) { return (block, index); }
        let upper = Vector<(K, V)>.withCapacity(BLOCK_LIMIT);
        while (self.blocks[block].length > BLOCK_LIMIT / 2) { upper.push(self.blocks[block].pop()!); }
        upper.asMutSlice().reverse();
        self.blocks.insert(block + 1, upper);
        const kept = self.blocks[block].length;
        return index < kept ? (block, index) : (block + 1, index - kept);
    }

    // The key can have another type that compares with those of the map, such as
    // `str` for `String`.
    function get<Q = K>(self: &SortedMap<K, V>, key: Q): (&V) | null {
        const place = self.locate(&key);
        return self.holds(place, &key) ? Some(&self.blocks[place.0][place.1].1) : null;
    }

    function getMut<Q = K>(self: &mut SortedMap<K, V>, key: Q): (&mut V) | null {
        const place = self.locate(&key);
        return self.holds(place, &key) ? Some(&mut self.blocks[place.0][place.1].1) : null;
    }

    // The value of a key that has to be there, also written as `map[key]`.
    @caller
    function at<Q = K>(self: &SortedMap<K, V>, key: Q): &V {
        return self.get(key) ?? panic("the map has no such key");
    }

    @caller
    function atMut<Q = K>(self: &mut SortedMap<K, V>, key: Q): &mut V {
        return self.getMut(key) ?? panic("the map has no such key");
    }

    function has<Q = K>(self: &SortedMap<K, V>, key: Q): bool {
        return self.holds(self.locate(&key), &key);
    }

    function remove<Q = K>(self: &mut SortedMap<K, V>, key: Q): V | null {
        const place = self.locate(&key);
        if (!self.holds(place, &key)) { return null; }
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

    // The keys in their order.
    function keys(self: &SortedMap<K, V>): SortedKeys<K, V> {
        return SortedKeys { entries: self.iterate() };
    }

    // The values in the order of their keys.
    function values(self: &SortedMap<K, V>): SortedValues<K, V> {
        return SortedValues { entries: self.iterate() };
    }

    // Consume the map and yield its keys and values in the order of the keys.
    function intoIterator(self: SortedMap<K, V>): SortedElements<K, V> {
        return SortedElements<K, V> { blocks: self.blocks.intoIterator(), block: Vector<(K, V)>.new().intoIterator() };
    }

    // The entries from a key on. Use `takeWhile` for an upper end.
    function from<Q = K>(self: &SortedMap<K, V>, key: Q): SortedEntries<K, V> {
        const (block, index) = self.locate(&key);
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

extend<K, V> SortedEntries<K, V> {
    // The same entries from the last to the first.
    function reverse(self: SortedEntries<K, V>): SortedBackward<K, V> {
        const end = self.map.blocks.length;
        return SortedBackward { map: self.map, first: self.block, firstIndex: self.index, block: end, index: 0 };
    }
}

export struct SortedBackward<K, V> implements Iterator<(&K, &V)> {
    private map: &SortedMap<K, V>;
    // The entry that comes last.
    private first: usize;
    private firstIndex: usize;
    // The entry after the next one.
    private block: usize;
    private index: usize;

    function next(self: &mut SortedBackward<K, V>): (&K, &V) | null {
        if (self.block < self.first || self.block == self.first && self.index <= self.firstIndex) { return null; }
        if (self.index == 0) {
            self.block -= 1;
            self.index = self.map.blocks[self.block].length;
        }
        self.index -= 1;
        const entry = &self.map.blocks[self.block][self.index];
        return Some((&entry.0, &entry.1));
    }
}

export struct SortedKeys<K, V> implements Iterator<&K> {
    private entries: SortedEntries<K, V>;

    function next(self: &mut SortedKeys<K, V>): (&K) | null {
        return self.entries.next().map((entry) => entry.0);
    }
}

export struct SortedValues<K, V> implements Iterator<&V> {
    private entries: SortedEntries<K, V>;

    function next(self: &mut SortedValues<K, V>): (&V) | null {
        return self.entries.next().map((entry) => entry.1);
    }
}
