// A set of small numbers that needs one bit for each.
export struct BitSet implements Clone, Equal {
    private words: Vector<u64>;

    function new(): BitSet {
        return BitSet { words: Vector.new() };
    }

    // Add a number. Returns whether it is new.
    function add(self: &mut BitSet, value: usize): bool {
        const word = value / 64;
        if (word >= self.words.length) { self.words.resize(word + 1, 0); }
        const mask = (1 as u64) << (value % 64);
        const isNew = (self.words[word] & mask) == 0;
        self.words[word] |= mask;
        return isNew;
    }

    // Remove a number. Returns whether it was there.
    function remove(self: &mut BitSet, value: usize): bool {
        if (!self.has(value)) { return false; }
        self.words[value / 64] &= ~((1 as u64) << (value % 64));
        return true;
    }

    function has(self: &BitSet, value: usize): bool {
        return value / 64 < self.words.length && (self.words[value / 64] >> (value % 64) & 1) == 1;
    }

    // How many numbers are in the set.
    function count(self: &BitSet): usize {
        let count: usize = 0;
        for (const word of &self.words) { count += word.countOnes() as usize; }
        return count;
    }

    function isEmpty(self: &BitSet): bool {
        return self.words.asSlice().every((word) => *word == 0);
    }

    function clear(self: &mut BitSet): void {
        self.words.clear();
    }

    // Add all numbers of another set.
    function addAll(self: &mut BitSet, other: &BitSet): void {
        if (self.words.length < other.words.length) { self.words.resize(other.words.length, 0); }
        for (const i of 0..other.words.length) { self.words[i] |= other.words[i]; }
    }

    // Remove all numbers that are not in another set.
    function keepAll(self: &mut BitSet, other: &BitSet): void {
        for (const i of 0..self.words.length) { self.words[i] &= i < other.words.length ? other.words[i] : 0; }
    }

    // Remove all numbers of another set.
    function removeAll(self: &mut BitSet, other: &BitSet): void {
        for (const i of 0..self.words.length.min(other.words.length)) { self.words[i] &= ~other.words[i]; }
    }

    // The numbers in increasing order.
    function iterate(self: &BitSet): BitSetNumbers {
        return BitSetNumbers { words: &self.words, at: 0, left: self.words.get(0).map((word) => *word) ?? 0 };
    }

    // Sets with the same numbers are equal, whatever their capacity.
    function equals(self: &BitSet, other: &BitSet): bool {
        for (const i of 0..self.words.length.max(other.words.length)) {
            const left = i < self.words.length ? self.words[i] : 0;
            const right = i < other.words.length ? other.words[i] : 0;
            if (left != right) { return false; }
        }
        return true;
    }
}

export struct BitSetNumbers implements Iterator<usize> {
    private words: []u64;
    private at: usize;
    // Bits of the current word that are still to come.
    private left: u64;

    function next(self: &mut BitSetNumbers): usize | null {
        while (self.left == 0) {
            self.at += 1;
            if (self.at >= self.words.length) { return null; }
            self.left = self.words[self.at];
        }
        const bit = self.left.trailingZeros() as usize;
        self.left &= self.left - 1;
        return Some(self.at * 64 + bit);
    }
}
