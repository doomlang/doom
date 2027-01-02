// Hash maps that keep the order of insertion.
import { replace } from "./memory.dm";
import { Vector, VectorIterator } from "./vector.dm";
import { Iterator } from "./core/interfaces.dm";
import { hashSeed } from "./core/numbers.dm";

const EMPTY: u32 = 0xFFFFFFFF;

// Up to this many entries are searched one after the other, without hashes or
// a table of slots. This is faster, and small maps take a single allocation.
const SMALL: usize = 8;

struct Entry<K, V> implements Clone {
    hash: u64;
    key: K;
    value: V;
}

// A hash map that iterates in insertion order.
//
// Lookups accept any type that can be compared with the key and hashes the
// same way, so a `Map<String, T>` can be searched with a `str`.
export struct Map<K, V> implements Clone {
    private entries: Vector<Entry<K, V> | null>;
    private slots: Vector<u32>;
    private seed: u64;
    readonly length: usize;

    function new(): Map<K, V> {
        return Map<K, V> { entries: Vector.new(), slots: Vector.new(), seed: hashSeed(), length: 0 };
    }

    // A map with copies of some entries, of which the last one counts for each
    // key: `Map.from([("a", 1), ("b", 2)])`.
    function from(entries: [](K, V)): Map<K, V> {
        let map = Map<K, V>.new();
        for (const entry of entries) {
            const (key, value) = copyOf(entry);
            const _ = map.set(key, value);
        }
        return map;
    }

    function isEmpty(self: &Map<K, V>): bool {
        return self.length == 0;
    }

    // Slot of a key and the index of its entry, or the empty slot where its
    // probe sequence ends.
    private function locate<Q>(self: &Map<K, V>, hash: u64, key: &Q): (usize, u32) {
        const mask = self.slots.length - 1;
        let slot = (hash & (mask as u64)) as usize;
        while (true) {
            const index = self.slots[slot];
            if (index == EMPTY) { return (slot, EMPTY); }
            const entry = &self.entries[index as usize];
            match (entry) {
                Some(found) => {
                    if (found.hash == hash && found.key == *key) { return (slot, index); }
                },
                None => {},
            }
            slot = (slot + 1) & mask;
        }
        return (0, EMPTY);
    }

    private function scan<Q>(self: &Map<K, V>, key: &Q): u32 {
        for (const i of 0..self.entries.length) {
            match (&self.entries[i]) {
                Some(entry) => { if (entry.key == *key) { return i as u32; } },
                None => {},
            }
        }
        return EMPTY;
    }

    private function find<Q>(self: &Map<K, V>, key: &Q): u32 {
        if (self.slots.length == 0) { return self.scan(key); }
        if (self.length == 0) { return EMPTY; }
        return self.locate(key.hash(self.seed), key).1;
    }

    // Drop the places of removed entries.
    private function compact(self: &mut Map<K, V>): void {
        if (self.length == self.entries.length) { return; }
        const old = replace(&mut self.entries, Vector.withCapacity(self.length + 1));
        for (const entry of old.intoIterator()) {
            match (entry) {
                Some(live) => { self.entries.push(Some(live)); },
                None => {},
            }
        }
    }

    private function rebuild(self: &mut Map<K, V>, count: usize): void {
        self.compact();
        if (self.slots.length == 0) {
            for (const i of 0..self.entries.length) {
                match (&mut self.entries[i]) {
                    Some(entry) => { entry.hash = entry.key.hash(self.seed); },
                    None => {},
                }
            }
        }
        self.slots.clear();
        self.slots.resize(count, EMPTY);
        const mask = count - 1;
        for (const i of 0..self.entries.length) {
            match (&self.entries[i]) {
                Some(entry) => {
                    let slot = (entry.hash & (mask as u64)) as usize;
                    while (self.slots[slot] != EMPTY) { slot = (slot + 1) & mask; }
                    self.slots[slot] = i as u32;
                },
                None => {},
            }
        }
    }

    // Insert or overwrite a value and return the one it replaced, also written
    // as `map[key] = value;`.
    function set(self: &mut Map<K, V>, key: K, value: V): V | null {
        const (index, unused) = self.place(key, value);
        if (unused == null) { return null; }
        match (&mut self.entries[index]) {
            Some(entry) => { return replace(&mut entry.value, unused!); },
            None => { return null; },
        }
    }

    // The value of a key, after inserting the given one if there is none.
    //
    //     *counts.getOrSet(word, 0) += 1;
    function getOrSet(self: &mut Map<K, V>, key: K, value: V): &mut V {
        const (index, _) = self.place(key, value);
        match (&mut self.entries[index]) {
            Some(entry) => { return &mut entry.value; },
            None => { panic("the entry of a map is missing"); },
        }
    }

    // Index of the entry for a key, and the value if it was not needed.
    private function place(self: &mut Map<K, V>, key: K, value: V): (usize, V | null) {
        if (self.slots.length == 0) {
            const index = self.scan(&key);
            if (index != EMPTY) { return (index as usize, Some(value)); }
            if (self.entries.length >= SMALL) { self.compact(); }
            if (self.entries.length < SMALL) {
                self.entries.push(Some(Entry<K, V> { hash: 0, key, value }));
                self.length += 1;
                return (self.entries.length - 1, null);
            }
        }
        // Removed entries keep their slots, so they count toward the load.
        if ((self.entries.length + 1) * 4 > self.slots.length * 3) {
            let count: usize = 8;
            while ((self.length + 1) * 2 > count) { count *= 2; }
            self.rebuild(count);
        }
        const hash = key.hash(self.seed);
        const (slot, index) = self.locate(hash, &key);
        if (index != EMPTY) { return (index as usize, Some(value)); }
        self.slots[slot] = self.entries.length as u32;
        self.entries.push(Some(Entry<K, V> { hash, key, value }));
        self.length += 1;
        return (self.entries.length - 1, null);
    }

    function get<Q = K>(self: &Map<K, V>, key: Q): (&V) | null {
        const index = self.find(&key);
        if (index == EMPTY) { return null; }
        return match (&self.entries[index as usize]) {
            Some(entry) => Some(&entry.value),
            None => null,
        };
    }

    function getMut<Q = K>(self: &mut Map<K, V>, key: Q): (&mut V) | null {
        const index = self.find(&key);
        if (index == EMPTY) { return null; }
        return match (&mut self.entries[index as usize]) {
            Some(entry) => Some(&mut entry.value),
            None => null,
        };
    }

    // The value of a key that has to be there, also written as `map[key]`.
    @caller
    function at<Q = K>(self: &Map<K, V>, key: Q): &V {
        return self.get(key) ?? panic("the map has no such key");
    }

    @caller
    function atMut<Q = K>(self: &mut Map<K, V>, key: Q): &mut V {
        return self.getMut(key) ?? panic("the map has no such key");
    }

    function has<Q = K>(self: &Map<K, V>, key: Q): bool {
        return self.find(&key) != EMPTY;
    }

    function remove<Q = K>(self: &mut Map<K, V>, key: Q): V | null {
        const index = self.find(&key);
        if (index == EMPTY) { return null; }
        self.length -= 1;
        const entry = replace(&mut self.entries[index as usize], null);
        return match (entry) {
            Some(removed) => Some(removed.value),
            None => null,
        };
    }

    // Remove the entries for which the function returns false.
    function retain(self: &mut Map<K, V>, keep: (&K, &mut V) => bool): void {
        for (const i of 0..self.entries.length) {
            const stays = match (&mut self.entries[i]) { Some(entry) => keep(&entry.key, &mut entry.value), None => true };
            if (!stays) {
                self.entries[i] = null;
                self.length -= 1;
            }
        }
    }

    function clear(self: &mut Map<K, V>): void {
        self.entries.clear();
        self.slots.clear();
        self.length = 0;
    }

    // Iterate over (key, value) reference pairs in insertion order.
    function iterate(self: &Map<K, V>): MapIterator<K, V> {
        return MapIterator<K, V> { entries: &self.entries, next: 0 };
    }

    // Consume the map and yield its keys and values in insertion order.
    function intoIterator(self: Map<K, V>): MapEntries<K, V> {
        return MapEntries<K, V> { entries: self.entries.intoIterator() };
    }

    function keys(self: &Map<K, V>): MapKeys<K, V> {
        return MapKeys<K, V> { entries: self.iterate() };
    }

    function values(self: &Map<K, V>): MapValues<K, V> {
        return MapValues<K, V> { entries: self.iterate() };
    }
}

// Maps are equal when they have the same entries in any order.
extend<K, V extends Equal> Map<K, V> implements Equal {
    function equals(self: &Map<K, V>, other: &Map<K, V>): bool {
        if (self.length != other.length) { return false; }
        for (const (key, value) of self) {
            match (other.get(key)) {
                Some(found) => { if (*found != *value) { return false; } },
                None => { return false; },
            }
        }
        return true;
    }
}

extend<K extends Display, V extends Display> Map<K, V> implements Display {
    function format(self: &Map<K, V>, out: &mut String): void {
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

export struct MapIterator<K, V> implements Iterator<(&K, &V)> {
    private entries: [](Entry<K, V> | null);
    private next: usize;

    function next(self: &mut MapIterator<K, V>): (&K, &V) | null {
        while (self.next < self.entries.length) {
            const index = self.next;
            self.next += 1;
            match (&self.entries[index]) {
                Some(entry) => { return (&entry.key, &entry.value); },
                None => {},
            }
        }
        return null;
    }
}

export struct MapEntries<K, V> implements Iterator<(K, V)> {
    private entries: VectorIterator<Entry<K, V> | null>;

    function next(self: &mut MapEntries<K, V>): (K, V) | null {
        while (true) {
            const place = self.entries.next();
            if (place.isNone()) { return null; }
            match (place!) {
                Some(entry) => { return (entry.key, entry.value); },
                // It was removed before.
                None => {},
            }
        }
    }
}

export struct MapKeys<K, V> implements Iterator<&K> {
    private entries: MapIterator<K, V>;

    function next(self: &mut MapKeys<K, V>): (&K) | null {
        const pair = self.entries.next();
        if (pair == null) { return null; }
        return pair!.0;
    }
}

export struct MapValues<K, V> implements Iterator<&V> {
    private entries: MapIterator<K, V>;

    function next(self: &mut MapValues<K, V>): (&V) | null {
        const pair = self.entries.next();
        if (pair == null) { return null; }
        return pair!.1;
    }
}
