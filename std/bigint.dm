// Whole numbers of any size.
import { truncate, wrappingAdd, wrappingSub } from "./core/intrinsics.dm";

// Numbers with more words than this are multiplied in halves.
const HALVES: usize = 40;
// The largest power of ten in one word, and its digits.
const CHUNK: u64 = 10000000000000000000;
const CHUNK_DIGITS: usize = 19;

export struct BigInt implements Add, Clone, Display, Divide, Equal, Hashable, Multiply, Negate, Ordered, Remainder, Subtract {
    // From low to high, without zeros at the end.
    private words: Vector<u64>;
    private negative: bool;

    function from(value: i64): BigInt {
        return BigInt.signed(Vector.from([wide(value)]), value < 0);
    }

    function fromU64(value: u64): BigInt {
        return BigInt.signed(Vector.from([value]), false);
    }

    private function signed(words: Vector<u64>, negative: bool): BigInt {
        let own = words;
        trim(&mut own);
        const isZero = own.isEmpty();
        return BigInt { words: own, negative: negative && !isZero };
    }

    // Read decimal digits with an optional sign.
    function parse(text: str): BigInt | null {
        const negative = text.startsWith("-");
        let rest = negative || text.startsWith("+") ? text[1..] : text;
        if (rest.isEmpty() || !rest.bytes().every((byte) => *byte >= '0' && *byte <= '9')) { return null; }
        let words = Vector<u64>.new();
        let first = rest.length % CHUNK_DIGITS;
        if (first == 0) { first = CHUNK_DIGITS; }
        while (!rest.isEmpty()) {
            scale(&mut words, CHUNK, rest[..first].parseU64()!);
            rest = rest[first..];
            first = CHUNK_DIGITS;
        }
        return BigInt.signed(words, negative);
    }

    // Read the digits of a number without a sign, the highest byte first.
    function fromBytes(bytes: []u8): BigInt {
        let words = Vector<u64>.new();
        words.resize(bytes.length / 8 + 1, 0);
        for (const i of 0..bytes.length) { words[i / 8] |= (bytes[bytes.length - 1 - i] as u64) << (i % 8 * 8); }
        return BigInt.signed(words, false);
    }

    // The absolute value, the highest byte first, without leading zeros.
    function toBytes(self: &BigInt): Vector<u8> {
        let out = Vector<u8>.new();
        const count = (self.bitLength() + 7) / 8;
        for (const i of 0..count) {
            const place = count - 1 - i;
            out.push((self.words[place / 8] >> (place % 8 * 8) & 255) as u8);
        }
        return out;
    }

    // The value, unless it needs more bits.
    function toI64(self: &BigInt): i64 | null {
        if (self.words.isEmpty()) { return Some(0); }
        if (self.words.length > 1) { return null; }
        const word = self.words[0];
        if (self.negative) { return word <= 1 << 63 ? Some(truncate<i64, u64>(wrappingSub(0, word))) : null; }
        return word < 1 << 63 ? Some(word as i64) : null;
    }

    function toU64(self: &BigInt): u64 | null {
        return self.negative || self.words.length > 1 ? null : Some(self.words.get(0).map((word) => *word) ?? 0);
    }

    function isZero(self: &BigInt): bool {
        return self.words.isEmpty();
    }

    function isNegative(self: &BigInt): bool {
        return self.negative;
    }

    function isOdd(self: &BigInt): bool {
        return !self.words.isEmpty() && (self.words[0] & 1) == 1;
    }

    // Number of bits of the absolute value.
    function bitLength(self: &BigInt): usize {
        const last = self.words.last();
        return last == null ? 0 : self.words.length * 64 - last!.leadingZeros() as usize;
    }

    // Whether a bit of the absolute value is set.
    function bit(self: &BigInt, index: usize): bool {
        return index / 64 < self.words.length && (self.words[index / 64] >> (index % 64) & 1) == 1;
    }

    function negated(self: &BigInt): BigInt {
        return BigInt.signed(self.words.clone(), !self.negative);
    }

    function abs(self: &BigInt): BigInt {
        return BigInt.signed(self.words.clone(), false);
    }

    // What the operators do.
    function add(self: &BigInt, other: &BigInt): BigInt { return self.plus(other); }
    function subtract(self: &BigInt, other: &BigInt): BigInt { return self.minus(other); }
    function multiply(self: &BigInt, other: &BigInt): BigInt { return self.times(other); }
    @caller
    function divide(self: &BigInt, other: &BigInt): BigInt { return self.divideBy(other).0; }
    @caller
    function remainder(self: &BigInt, other: &BigInt): BigInt { return self.divideBy(other).1; }
    function negate(self: &BigInt): BigInt { return self.negated(); }

    function plus(self: &BigInt, other: &BigInt): BigInt {
        return self.combined(other, other.negative);
    }

    function minus(self: &BigInt, other: &BigInt): BigInt {
        return self.combined(other, !other.negative);
    }

    private function combined(self: &BigInt, other: &BigInt, negative: bool): BigInt {
        if (self.negative == negative) {
            let words = self.words.clone();
            addTo(&mut words, &other.words);
            return BigInt.signed(words, negative);
        }
        const selfIsLarger = compareWords(&self.words, &other.words) >= 0;
        const (large, small) = selfIsLarger ? (&self.words, &other.words) : (&other.words, &self.words);
        let words = large.clone();
        subtractFrom(words.asMutSlice(), small);
        return BigInt.signed(words, selfIsLarger ? self.negative : negative);
    }

    function times(self: &BigInt, other: &BigInt): BigInt {
        return BigInt.signed(multiply(&self.words, &other.words), self.negative != other.negative);
    }

    // The quotient, rounded towards zero, and the rest, which has the sign of
    // this number. The divisor must not be zero.
    @caller
    function divideBy(self: &BigInt, other: &BigInt): (BigInt, BigInt) {
        assert(!other.isZero(), "division by zero");
        const (quotient, rest) = divide(&self.words, &other.words);
        return (BigInt.signed(quotient, self.negative != other.negative), BigInt.signed(rest, self.negative));
    }

    // The rest that is not negative, for a positive divisor.
    @caller
    function modulo(self: &BigInt, other: &BigInt): BigInt {
        const (_, rest) = self.divideBy(other);
        return rest.negative ? rest.plus(other) : rest;
    }

    function pow(self: &BigInt, exponent: u32): BigInt {
        let result = BigInt.from(1);
        let base = self.clone();
        let left = exponent;
        while (left > 0) {
            if ((left & 1) == 1) { result = result.times(&base); }
            left >>= 1;
            if (left > 0) { base = base.times(&base); }
        }
        return result;
    }

    // This number to a power that is not negative, modulo a positive number.
    // The time depends on the values, so do not use it with secret keys.
    @caller
    function powModulo(self: &BigInt, exponent: &BigInt, modulus: &BigInt): BigInt {
        assert(!exponent.negative, "the exponent is negative");
        let result = BigInt.from(1).modulo(modulus);
        const base = self.modulo(modulus);
        const bits = exponent.bitLength();
        for (const i of 0..bits) {
            result = result.times(&result).modulo(modulus);
            if (exponent.bit(bits - 1 - i)) { result = result.times(&base).modulo(modulus); }
        }
        return result;
    }

    // The largest number that divides both.
    function gcd(self: &BigInt, other: &BigInt): BigInt {
        let (left, right) = (self.abs(), other.abs());
        while (!right.isZero()) {
            const (_, rest) = left.divideBy(&right);
            left = right;
            right = rest;
        }
        return left;
    }

    // Multiply by a power of two.
    function shiftLeft(self: &BigInt, count: usize): BigInt {
        let words = Vector<u64>.new();
        words.resize(count / 64, 0);
        words.append(&self.words);
        const bits = count % 64;
        if (bits > 0) {
            words.push(0);
            shiftWords(words.asMutSlice()[count / 64..], bits);
        }
        return BigInt.signed(words, self.negative);
    }

    // Divide by a power of two, rounded towards zero.
    function shiftRight(self: &BigInt, count: usize): BigInt {
        if (count / 64 >= self.words.length) { return BigInt.from(0); }
        let words = Vector.from(self.words.asSlice()[count / 64..]);
        unshiftWords(words.asMutSlice(), count % 64);
        return BigInt.signed(words, self.negative);
    }

    function equals(self: &BigInt, other: &BigInt): bool {
        return self.negative == other.negative && self.words == other.words;
    }

    function compare(self: &BigInt, other: &BigInt): i32 {
        if (self.negative != other.negative) { return self.negative ? -1 : 1; }
        const order = compareWords(&self.words, &other.words);
        return self.negative ? -order : order;
    }

    function hash(self: &BigInt, seed: u64): u64 {
        return self.negative.hash(self.words.hash(seed));
    }

    function format(self: &BigInt, out: &mut String): void {
        if (self.words.isEmpty()) {
            out.push("0");
            return;
        }
        let rest = self.words.clone();
        let chunks = Vector<u64>.new();
        while (!rest.isEmpty()) { chunks.push(divideSmall(&mut rest, CHUNK)); }
        if (self.negative) { out.push("-"); }
        out.push(`${chunks.pop()!}`);
        while (!chunks.isEmpty()) {
            const digits = `${chunks.pop()!}`;
            for (const _ of digits.length..CHUNK_DIGITS) { out.push("0"); }
            out.push(&digits);
        }
    }
}

function wide(value: i64): u64 {
    const bits = truncate<u64, i64>(value);
    return value < 0 ? wrappingSub(0, bits) : bits;
}

function trim(words: &mut Vector<u64>): void {
    while (words.length > 0 && words[words.length - 1] == 0) { words.pop(); }
}

// Compare numbers without zeros at the end.
function compareWords(left: []u64, right: []u64): i32 {
    if (left.length != right.length) { return left.length < right.length ? -1 : 1; }
    let i = left.length;
    while (i > 0) {
        i -= 1;
        if (left[i] != right[i]) { return left[i] < right[i] ? -1 : 1; }
    }
    return 0;
}

// Multiply by a word and add a word.
function scale(words: &mut Vector<u64>, factor: u64, add: u64): void {
    let carry = add as u128;
    for (const word of words.asMutSlice()) {
        const product = *word as u128 * factor as u128 + carry;
        *word = truncate<u64, u128>(product);
        carry = product >> 64;
    }
    if (carry > 0) { words.push(carry as u64); }
}

// Divide by a word and return the rest.
function divideSmall(words: &mut Vector<u64>, by: u64): u64 {
    let rest: u128 = 0;
    let i = words.length;
    while (i > 0) {
        i -= 1;
        const value = rest << 64 | words[i] as u128;
        words[i] = (value / by as u128) as u64;
        rest = value % by as u128;
    }
    trim(words);
    return rest as u64;
}

function addTo(words: &mut Vector<u64>, other: []u64): void {
    if (words.length < other.length) { words.resize(other.length, 0); }
    if (addAt(words.asMutSlice(), other)) { words.push(1); }
}

// Add to the low end of a number that is at least as long. Returns the carry.
function addAt(words: []mut u64, other: []u64): bool {
    let carry: u64 = 0;
    for (const i of 0..other.length) {
        const sum = words[i] as u128 + other[i] as u128 + carry as u128;
        words[i] = truncate<u64, u128>(sum);
        carry = (sum >> 64) as u64;
    }
    let i = other.length;
    while (carry > 0 && i < words.length) {
        words[i] = wrappingAdd(words[i], 1);
        carry = words[i] == 0 ? 1 : 0;
        i += 1;
    }
    return carry > 0;
}

// Subtract a number that is not larger.
function subtractFrom(words: []mut u64, other: []u64): void {
    let borrow: u64 = 0;
    for (const i of 0..words.length) {
        if (i >= other.length && borrow == 0) { return; }
        const by = i < other.length ? other[i] : 0;
        const first = wrappingSub(words[i], by);
        const second = wrappingSub(first, borrow);
        borrow = words[i] < by || first < borrow ? 1 : 0;
        words[i] = second;
    }
}

// The product, which can have zeros at the end.
function multiply(left: []u64, right: []u64): Vector<u64> {
    let out = Vector<u64>.new();
    out.resize(left.length + right.length, 0);
    const (long, short) = left.length >= right.length ? (left, right) : (right, left);
    if (short.length < HALVES) {
        for (const i of 0..short.length) {
            const factor = short[i] as u128;
            let carry: u128 = 0;
            const place = out.asMutSlice()[i..];
            for (const j of 0..long.length) {
                const sum = long[j] as u128 * factor + place[j] as u128 + carry;
                place[j] = truncate<u64, u128>(sum);
                carry = sum >> 64;
            }
            place[long.length] = carry as u64;
        }
        return out;
    }
    if (long.length >= short.length * 2) {
        // Pieces that are as long as the shorter number.
        let at: usize = 0;
        for (const piece of long.chunks(short.length)) {
            addAt(out.asMutSlice()[at..], trimmed(&multiply(piece, short)));
            at += piece.length;
        }
        return out;
    }
    // Karatsuba: three products of half the length instead of four.
    const half = (long.length + 1) / 2;
    const low = multiply(long[..half], short[..half]);
    const high = multiply(long[half..], short[half..]);
    let longSum = long[..half].toVector();
    addTo(&mut longSum, long[half..]);
    let shortSum = short[..half].toVector();
    addTo(&mut shortSum, short[half..]);
    let middle = multiply(&longSum, &shortSum);
    subtractFrom(middle.asMutSlice(), &low);
    subtractFrom(middle.asMutSlice(), &high);
    out.asMutSlice()[..low.length].copyFrom(&low);
    out.asMutSlice()[half * 2..].copyFrom(&high);
    addAt(out.asMutSlice()[half..], trimmed(&middle));
    return out;
}

function trimmed(words: []u64): []u64 {
    let length = words.length;
    while (length > 0 && words[length - 1] == 0) { length -= 1; }
    return words[..length];
}

// Shift by less than a word. The highest word must have space.
function shiftWords(words: []mut u64, bits: usize): void {
    if (bits == 0) { return; }
    let i = words.length;
    while (i > 0) {
        i -= 1;
        const below = i > 0 ? words[i - 1] >> (64 - bits) : 0;
        words[i] = words[i] << bits | below;
    }
}

function unshiftWords(words: []mut u64, bits: usize): void {
    if (bits == 0) { return; }
    for (const i of 0..words.length) {
        const above = i + 1 < words.length ? words[i + 1] << (64 - bits) : 0;
        words[i] = words[i] >> bits | above;
    }
}

// Quotient and rest, by Knuth's algorithm D.
function divide(left: []u64, right: []u64): (Vector<u64>, Vector<u64>) {
    if (compareWords(left, right) < 0) { return (Vector<u64>.new(), left.toVector()); }
    const n = right.length;
    if (n == 1) {
        let quotient = left.toVector();
        const rest = divideSmall(&mut quotient, right[0]);
        return (quotient, Vector.from([rest]));
    }
    // With the highest bit of the divisor set, guesses are off by at most two.
    const bits = right[n - 1].leadingZeros() as usize;
    let by = right.toVector();
    shiftWords(by.asMutSlice(), bits);
    let rest = left.toVector();
    rest.push(0);
    shiftWords(rest.asMutSlice(), bits);
    const (high, next) = (by[n - 1] as u128, by[n - 2] as u128);
    let quotient = Vector<u64>.new();
    quotient.resize(left.length - n + 1, 0);
    let j = quotient.length;
    while (j > 0) {
        j -= 1;
        const top = (rest[j + n] as u128) << 64 | rest[j + n - 1] as u128;
        let guess = top / high;
        let over = top % high;
        while (over >> 64 == 0 && (guess >> 64 != 0 || guess * next > (over << 64 | rest[j + n - 2] as u128))) {
            guess -= 1;
            over += high;
        }
        let digit = guess as u64;
        const place = rest.asMutSlice()[j..j + n + 1];
        if (subtractProduct(place, &by, digit)) {
            digit -= 1;
            addAt(place, &by);
        }
        quotient[j] = digit;
    }
    unshiftWords(rest.asMutSlice(), bits);
    return (quotient, rest);
}

// Subtract a multiple. Returns whether the result is below zero.
function subtractProduct(words: []mut u64, by: []u64, factor: u64): bool {
    let carry: u128 = 0;
    let borrow: u64 = 0;
    for (const i of 0..words.length) {
        const product = i < by.length ? by[i] as u128 * factor as u128 + carry : carry;
        const low = truncate<u64, u128>(product);
        carry = product >> 64;
        const first = wrappingSub(words[i], low);
        const second = wrappingSub(first, borrow);
        borrow = words[i] < low || first < borrow ? 1 : 0;
        words[i] = second;
    }
    return borrow > 0;
}
