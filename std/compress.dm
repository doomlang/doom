// Compression with DEFLATE from RFC 1951, and the gzip and zlib formats
// around it.
import { ByteReader, ByteWriter } from "./binary.dm";
import { Box } from "./box.dm";
import { crc32 } from "./hash.dm";

export enum CompressError implements Display, Equal {
    // The data ends too early.
    Truncated,
    // The data is not in the expected format.
    Invalid,
    // The checksum or length does not fit the data.
    Corrupt,
    // The result would be larger than the limit.
    TooLarge,

    function format(self: &CompressError, out: &mut String): void {
        out.push(match (self) {
            Truncated => "the compressed data ends too early",
            Invalid => "the compressed data is invalid",
            Corrupt => "the checksum of the compressed data is wrong",
            TooLarge => "the data is larger than allowed",
        });
    }
}

const WINDOW: usize = 32768;
const MAX_MATCH: usize = 258;
const LENGTH_BASE: [u16; 29] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
];
const LENGTH_EXTRA: [u8; 29] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
const DISTANCE_BASE: [u16; 30] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
    8193, 12289, 16385, 24577,
];
const DISTANCE_EXTRA: [u8; 30] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
];
// The order in which the lengths of the code for code lengths are stored.
const ORDER: [u8; 19] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

function fixedLengths(): [u8; 288] {
    let lengths: [u8; 288] = [8; 288];
    for (const i of 144..256) { lengths[i] = 9; }
    for (const i of 256..280) { lengths[i] = 7; }
    return lengths;
}

// Decompression

const FAST_BITS: u32 = 10;

// A canonical prefix code. Short codes are found with one lookup, and the
// others by counting through the lengths.
struct Decoder {
    // Symbol times 16 plus the length, or zero.
    fast: [u16; 1024];
    count: [u16; 16];
    symbols: [u16; 288];

    function new(lengths: []u8): Decoder | null {
        let decoder = Decoder { fast: [0; 1024], count: [0; 16], symbols: [0; 288] };
        for (const length of lengths) { decoder.count[*length] += 1; }
        decoder.count[0] = 0;
        let start: [u16; 17] = [0; 17];
        let next: [u32; 17] = [0; 17];
        let code: u32 = 0;
        for (const length of 1..=15) {
            next[length] = code;
            code += decoder.count[length] as u32;
            if (code > 1 << length as u32) { return null; }
            code <<= 1;
            start[length + 1] = start[length] + decoder.count[length];
        }
        for (const symbol of 0..lengths.length) {
            const length = lengths[symbol] as u32;
            if (length == 0) { continue; }
            decoder.symbols[start[length]] = symbol as u16;
            start[length] += 1;
            if (length <= FAST_BITS) {
                let at = reversed(next[length], length);
                while (at < 1024) {
                    decoder.fast[at] = (symbol as u32 << 4 | length) as u16;
                    at += 1 << length;
                }
            }
            next[length] += 1;
        }
        return decoder;
    }
}

function reversed(code: u32, length: u32): u32 {
    let (rest, out) = (code, 0 as u32);
    for (const _ of 0..length) {
        out = out << 1 | rest & 1;
        rest >>= 1;
    }
    return out;
}

struct BitReader {
    bytes: []u8;
    at: usize;
    bits: u64;
    count: u32;

    // Have at least 32 bits, or everything that is left.
    function refill(self: &mut BitReader): void {
        while (self.count <= 56 && self.at < self.bytes.length) {
            self.bits |= self.bytes[self.at] as u64 << self.count;
            self.at += 1;
            self.count += 8;
        }
    }

    function take(self: &mut BitReader, count: u32): Result<u32, CompressError> {
        if (self.count < count) {
            self.refill();
            if (self.count < count) { return Err(CompressError.Truncated); }
        }
        const value = self.bits & ((1 as u64 << count) - 1);
        self.bits >>= count;
        self.count -= count;
        return Ok(value as u32);
    }

    function symbol(self: &mut BitReader, code: &Decoder): Result<u32, CompressError> {
        if (self.count < 15) { self.refill(); }
        const found = code.fast[(self.bits & 1023) as usize] as u32;
        if (found != 0) {
            const length = found & 15;
            if (length > self.count) { return Err(CompressError.Truncated); }
            self.bits >>= length;
            self.count -= length;
            return Ok(found >> 4);
        }
        let (value, first, index) = (0 as i32, 0 as i32, 0 as i32);
        let rest = self.bits;
        for (const length of 1..=15) {
            if (length as u32 > self.count) { return Err(CompressError.Truncated); }
            value |= (rest & 1) as i32;
            rest >>= 1;
            const count = code.count[length] as i32;
            if (value - count < first) {
                self.bits = rest;
                self.count -= length as u32;
                return Ok(code.symbols[(index + value - first) as usize] as u32);
            }
            index += count;
            first = (first + count) << 1;
            value <<= 1;
        }
        return Err(CompressError.Invalid);
    }
}

// Restore what `deflate` compressed, up to `limit` bytes.
export function inflate(bytes: []u8, limit: usize): Result<Vector<u8>, CompressError> {
    let out = Vector<u8>.new();
    inflateInto(bytes, limit, &mut out)?;
    return Ok(out);
}

// Append the restored data and return how many compressed bytes it took.
function inflateInto(bytes: []u8, limit: usize, out: &mut Vector<u8>): Result<usize, CompressError> {
    let input = BitReader { bytes: bytes, at: 0, bits: 0, count: 0 };
    const start = out.length;
    // A block can be as short as ten bits, so its code is only made once.
    let fixed: Box<(Decoder, Decoder)> | null = null;
    while (true) {
        const isLast = input.take(1)? == 1;
        match (input.take(2)?) {
            0 => {
                input.take(input.count % 8)?;
                const length = input.take(16)?;
                if (input.take(16)? != (length ^ 0xFFFF)) { return Err(CompressError.Invalid); }
                // The rest of the block follows after the bytes in the buffer.
                input.at -= (input.count / 8) as usize;
                input.bits = 0;
                input.count = 0;
                const end = input.at + length as usize;
                if (end > bytes.length) { return Err(CompressError.Truncated); }
                if (out.length - start + length as usize > limit) { return Err(CompressError.TooLarge); }
                out.append(bytes[input.at..end]);
                input.at = end;
            },
            1 => {
                if (fixed == null) { fixed = Box.new((Decoder.new(&fixedLengths())!, Decoder.new(&([5; 30] as [u8; 30]))!)); }
                const both = fixed!.get();
                codes(&mut input, &both.0, &both.1, start, limit, out)?;
            },
            2 => {
                const literalCount = input.take(5)? as usize + 257;
                const distanceCount = input.take(5)? as usize + 1;
                const lengthCount = input.take(4)? as usize + 4;
                if (literalCount > 286 || distanceCount > 30) { return Err(CompressError.Invalid); }
                let first: [u8; 19] = [0; 19];
                for (const i of 0..lengthCount) { first[ORDER[i]] = input.take(3)? as u8; }
                const code = Decoder.new(&first).okOr(CompressError.Invalid)?;
                let lengths: [u8; 316] = [0; 316];
                const total = literalCount + distanceCount;
                let at: usize = 0;
                while (at < total) {
                    const symbol = input.symbol(&code)?;
                    if (symbol < 16) {
                        lengths[at] = symbol as u8;
                        at += 1;
                        continue;
                    }
                    if (symbol == 16 && at == 0) { return Err(CompressError.Invalid); }
                    const value = symbol == 16 ? lengths[at - 1] : 0;
                    const count = match (symbol) {
                        16 => input.take(2)? + 3,
                        17 => input.take(3)? + 3,
                        _ => input.take(7)? + 11,
                    };
                    if (at + count as usize > total) { return Err(CompressError.Invalid); }
                    for (const _ of 0..count) {
                        lengths[at] = value;
                        at += 1;
                    }
                }
                const literals = Decoder.new(lengths[..literalCount]).okOr(CompressError.Invalid)?;
                const distances = Decoder.new(lengths[literalCount..total]).okOr(CompressError.Invalid)?;
                codes(&mut input, &literals, &distances, start, limit, out)?;
            },
            _ => { return Err(CompressError.Invalid); },
        }
        if (isLast) { return Ok(input.at - (input.count / 8) as usize); }
    }
    return Err(CompressError.Invalid);
}

// Restore the literals and matches of one block.
function codes(
    input: &mut BitReader, literals: &Decoder, distances: &Decoder, start: usize, limit: usize, out: &mut Vector<u8>,
): Result<void, CompressError> {
    while (true) {
        const symbol = input.symbol(literals)?;
        if (symbol < 256) {
            if (out.length - start >= limit) { return Err(CompressError.TooLarge); }
            out.push(symbol as u8);
            continue;
        }
        if (symbol == 256) { return Ok(); }
        if (symbol > 285) { return Err(CompressError.Invalid); }
        const kind = symbol as usize - 257;
        const length = LENGTH_BASE[kind] as usize + input.take(LENGTH_EXTRA[kind] as u32)? as usize;
        const far = input.symbol(distances)? as usize;
        if (far > 29) { return Err(CompressError.Invalid); }
        const distance = DISTANCE_BASE[far] as usize + input.take(DISTANCE_EXTRA[far] as u32)? as usize;
        const size = out.length;
        if (distance > size - start) { return Err(CompressError.Invalid); }
        if (size - start + length > limit) { return Err(CompressError.TooLarge); }
        // The match can overlap with what it produces.
        out.repeatEnd(distance, length);
    }
    return Ok();
}

// Compression

struct BitWriter {
    out: Vector<u8>;
    bits: u64;
    count: u32;

    // `count` is at most 32.
    function put(self: &mut BitWriter, value: u32, count: u32): void {
        self.bits |= value as u64 << self.count;
        self.count += count;
        while (self.count >= 8) {
            self.out.push((self.bits & 255) as u8);
            self.bits >>= 8;
            self.count -= 8;
        }
    }

    function align(self: &mut BitWriter): void {
        if (self.count > 0) { self.put(0, 8 - self.count); }
    }
}

// Lengths of a prefix code for symbols that occur this often.
function codeLengths(counts: []u32, most: u32, lengths: []mut u8): void {
    lengths.fill(0);
    // Leaves come first and inner nodes after them, both by weight.
    let order = Vector<u32>.new();
    for (const symbol of 0..counts.length) { if (counts[symbol] > 0) { order.push(symbol as u32); } }
    const leaves = order.length;
    if (leaves == 0) { return; }
    if (leaves == 1) {
        lengths[order[0]] = 1;
        return;
    }
    order.sortBy((a, b) => counts[*a] == counts[*b] ? a.compare(b) : counts[*a].compare(&counts[*b]));
    let weight = Vector<u64>.new();
    for (const symbol of &order) { weight.push(counts[*symbol] as u64); }
    let parent = Vector<u32>.new();
    parent.resize(2 * leaves - 1, 0);
    let (leaf, inner) = (0 as usize, leaves);
    for (const _ of 1..leaves) {
        let sum: u64 = 0;
        for (const _ of 0..2) {
            const useLeaf = leaf < leaves && (inner >= weight.length || weight[leaf] <= weight[inner]);
            const node = useLeaf ? leaf : inner;
            if (useLeaf) { leaf += 1; } else { inner += 1; }
            sum += weight[node];
            parent[node] = weight.length as u32;
        }
        weight.push(sum);
    }
    // Depths of all nodes, from the root down.
    let depth = Vector<u32>.new();
    depth.resize(parent.length, 0);
    let perLength: [u32; 64] = [0; 64];
    for (const node of (0..parent.length - 1).reverse()) {
        depth[node] = depth[parent[node]] + 1;
        if (node < leaves) { perLength[depth[node].min(most)] += 1; }
    }
    // Codes that were cut off take too much room. Longer codes for others
    // make up for it.
    let used: u32 = 0;
    for (const length of 1..=most) { used += perLength[length] << (most - length); }
    while (used > 1 << most) {
        perLength[most] -= 1;
        for (const length of (1..most).reverse()) {
            if (perLength[length] == 0) { continue; }
            perLength[length] -= 1;
            perLength[length + 1] += 2;
            break;
        }
        used -= 1;
    }
    // The rarest symbols get the longest codes.
    let at: usize = 0;
    for (const length of (1..=most).reverse()) {
        for (const _ of 0..perLength[length]) {
            lengths[order[at]] = length as u8;
            at += 1;
        }
    }
}

// The codes for some lengths, with their bits in the order of the output.
function assignCodes(lengths: []u8, codes: []mut u16): void {
    let count: [u32; 16] = [0; 16];
    for (const length of lengths) { count[*length] += 1; }
    count[0] = 0;
    let next: [u32; 16] = [0; 16];
    for (const length of 1..16) { next[length] = (next[length - 1] + count[length - 1]) << 1; }
    for (const symbol of 0..lengths.length) {
        const length = lengths[symbol];
        if (length == 0) { continue; }
        codes[symbol] = reversed(next[length], length as u32) as u16;
        next[length] += 1;
    }
}

function lengthSymbol(length: usize): usize {
    if (length == MAX_MATCH) { return 28; }
    if (length < 11) { return length - 3; }
    const extra = 29 - ((length - 3) as u32).leadingZeros() as usize;
    return extra * 4 + ((length - 3) >> extra);
}

function distanceSymbol(distance: usize): usize {
    if (distance < 5) { return distance - 1; }
    const extra = 30 - ((distance - 1) as u32).leadingZeros() as usize;
    return extra * 2 + ((distance - 1) >> extra);
}

// Literals and matches of one block. A match has its length above its distance.
struct Block {
    tokens: Vector<u32>;
    literals: [u32; 286];
    distances: [u32; 30];
}

// Lengths of both codes with repetitions replaced, as symbol and extra bits.
function shorten(lengths: []u8): Vector<(u8, u8)> {
    let out = Vector<(u8, u8)>.new();
    let at: usize = 0;
    while (at < lengths.length) {
        const value = lengths[at];
        let end = at + 1;
        while (end < lengths.length && lengths[end] == value) { end += 1; }
        let run = end - at;
        if (value != 0) {
            out.push((value, 0));
            run -= 1;
        }
        while (run >= 3) {
            const count = run.min(value != 0 ? 6 : 138);
            out.push(value != 0 ? (16, (count - 3) as u8) : count < 11 ? (17, (count - 3) as u8) : (18, (count - 11) as u8));
            run -= count;
        }
        for (const _ of 0..run) { out.push((value, 0)); }
        at = end;
    }
    return out;
}

function writeBlock(writer: &mut BitWriter, block: &mut Block, plain: []u8, isLast: bool): void {
    block.literals[256] = 1;
    let literals: [u8; 286] = [0; 286];
    let distances: [u8; 30] = [0; 30];
    codeLengths(&block.literals, 15, &mut literals);
    codeLengths(&block.distances, 15, &mut distances);
    // Some decoders want at least one distance.
    if (distances.iterate().every((length) => *length == 0)) { distances[0] = 1; }
    let literalCount: usize = 286;
    while (literalCount > 257 && literals[literalCount - 1] == 0) { literalCount -= 1; }
    let distanceCount: usize = 30;
    while (distanceCount > 1 && distances[distanceCount - 1] == 0) { distanceCount -= 1; }
    let both = Vector<u8>.from(literals[..literalCount]);
    both.append(distances[..distanceCount]);
    const short = shorten(&both);
    let lengthCounts: [u32; 19] = [0; 19];
    for (const item of &short) { lengthCounts[item.0] += 1; }
    let codeOfLengths: [u8; 19] = [0; 19];
    codeLengths(&lengthCounts, 7, &mut codeOfLengths);
    let used: usize = 19;
    while (used > 4 && codeOfLengths[ORDER[used - 1]] == 0) { used -= 1; }

    // Bits that each kind of block takes.
    const fixed = fixedLengths();
    let extra: usize = 0;
    let (dynamicBits, fixedBits) = (14 + used * 3, 0 as usize);
    for (const item of &short) {
        dynamicBits += codeOfLengths[item.0] as usize + (match (item.0) { 16 => 2 as usize, 17 => 3, 18 => 7, _ => 0 });
    }
    for (const i of 0..286) {
        const count = block.literals[i] as usize;
        dynamicBits += count * literals[i] as usize;
        fixedBits += count * fixed[i] as usize;
        if (i > 256) { extra += count * LENGTH_EXTRA[i - 257] as usize; }
    }
    for (const i of 0..30) {
        const count = block.distances[i] as usize;
        dynamicBits += count * distances[i] as usize;
        fixedBits += count * 5;
        extra += count * DISTANCE_EXTRA[i] as usize;
    }
    const plainBits = (plain.length + 5 * (plain.length / 65535 + 1)) * 8;
    if (plainBits <= dynamicBits.min(fixedBits) + extra) { return writePlain(writer, plain, isLast); }

    let literalCodes: [u16; 288] = [0; 288];
    let distanceCodes: [u16; 30] = [0; 30];
    writer.put(isLast ? 1 : 0, 1);
    if (fixedBits <= dynamicBits) {
        writer.put(1, 2);
        assignCodes(&fixed, &mut literalCodes);
        literals.copyFrom(fixed[..286]);
        distances = [5; 30];
    } else {
        writer.put(2, 2);
        writer.put((literalCount - 257) as u32, 5);
        writer.put((distanceCount - 1) as u32, 5);
        writer.put((used - 4) as u32, 4);
        for (const i of 0..used) { writer.put(codeOfLengths[ORDER[i]] as u32, 3); }
        let lengthCodes: [u16; 19] = [0; 19];
        assignCodes(&codeOfLengths, &mut lengthCodes);
        for (const (symbol, more) of &short) {
            writer.put(lengthCodes[*symbol] as u32, codeOfLengths[*symbol] as u32);
            if (*symbol >= 16) { writer.put(*more as u32, *symbol == 16 ? 2 : *symbol == 17 ? 3 : 7); }
        }
        assignCodes(&literals, &mut literalCodes);
    }
    assignCodes(&distances, &mut distanceCodes);
    for (const token of &block.tokens) {
        const length = (*token >> 16) as usize;
        if (length == 0) {
            writer.put(literalCodes[*token] as u32, literals[*token] as u32);
            continue;
        }
        const distance = (*token & 0xFFFF) as usize;
        const kind = lengthSymbol(length);
        writer.put(literalCodes[257 + kind] as u32, literals[257 + kind] as u32);
        writer.put((length - LENGTH_BASE[kind] as usize) as u32, LENGTH_EXTRA[kind] as u32);
        const far = distanceSymbol(distance);
        writer.put(distanceCodes[far] as u32, distances[far] as u32);
        writer.put((distance - DISTANCE_BASE[far] as usize) as u32, DISTANCE_EXTRA[far] as u32);
    }
    writer.put(literalCodes[256] as u32, literals[256] as u32);
}

function writePlain(writer: &mut BitWriter, bytes: []u8, isLast: bool): void {
    let rest = bytes;
    while (true) {
        const part = rest[..rest.length.min(65535)];
        rest = rest[part.length..];
        writer.put(isLast && rest.isEmpty() ? 1 : 0, 1);
        writer.put(0, 2);
        writer.align();
        writer.put(part.length as u32, 16);
        writer.put(part.length as u32 ^ 0xFFFF, 16);
        writer.out.append(part);
        if (rest.isEmpty()) { return; }
    }
}

const NONE: u32 = 0xFFFFFFFF;

struct Matcher {
    bytes: []u8;
    // Last position of each hash, and the one before each position.
    head: Vector<u32>;
    before: Vector<u32>;
    // How far to shift a hash, so it fits the table.
    shift: u32;
    tries: usize;

    // Remember a position and return the last one with the same hash.
    function enter(self: &mut Matcher, at: usize): u32 {
        const bytes = self.bytes;
        const word = bytes[at] as u32 | bytes[at + 1] as u32 << 8 | bytes[at + 2] as u32 << 16;
        const hash = (word.wrappingMul(0x9E3779B1) >> self.shift) as usize;
        const last = self.head[hash];
        self.before[at % WINDOW] = last;
        self.head[hash] = at as u32;
        return last;
    }

    // The longest match for a position as length and distance.
    function find(self: &Matcher, at: usize, first: u32, least: usize): (usize, usize) {
        const bytes = self.bytes;
        const most = MAX_MATCH.min(bytes.length - at);
        let (best, distance) = (least, 0 as usize);
        let place = first;
        for (const _ of 0..self.tries) {
            if (place == NONE || at - place as usize > WINDOW || best >= most) { break; }
            const from = place as usize;
            if (bytes[from + best] == bytes[at + best]) {
                let length: usize = 0;
                while (length < most && bytes[from + length] == bytes[at + length]) { length += 1; }
                if (length > best) {
                    best = length;
                    distance = at - from;
                }
            }
            const next = self.before[from % WINDOW];
            if (next != NONE && next >= place) { break; }
            place = next;
        }
        return distance == 0 ? (0, 0) : (best, distance);
    }
}

// Compress bytes.
export function deflate(bytes: []u8): Vector<u8> {
    let writer = BitWriter { out: Vector.new(), bits: 0, count: 0 };
    // Small inputs need small tables only.
    const shift = (bytes.length.min(WINDOW) as u32 | 255).leadingZeros();
    let matcher = Matcher { bytes: bytes, head: Vector.new(), before: Vector.new(), shift: shift, tries: 64 };
    matcher.head.resize(1 << (32 - shift), NONE);
    matcher.before.resize(bytes.length.min(WINDOW), NONE);
    let block = Block { tokens: Vector.new(), literals: [0; 286], distances: [0; 30] };
    let at: usize = 0;
    let blockStart: usize = 0;
    let known: (usize, usize) = (0, 0);
    let isKnown = false;
    while (at < bytes.length) {
        let found: (usize, usize) = isKnown ? known : (0, 0);
        if (!isKnown && at + 3 <= bytes.length) { found = matcher.find(at, matcher.enter(at), 2); }
        isKnown = false;
        if (found.0 >= 3 && found.0 < 32 && at + 4 <= bytes.length) {
            // The next position can have a better match.
            known = matcher.find(at + 1, matcher.enter(at + 1), found.0);
            isKnown = true;
            if (known.0 > found.0) { found = (0, 0); }
        }
        if (found.0 >= 3) {
            block.tokens.push((found.0 as u32) << 16 | (found.1 & 0xFFFF) as u32);
            block.literals[257 + lengthSymbol(found.0)] += 1;
            block.distances[distanceSymbol(found.1)] += 1;
            const end = at + found.0;
            at += isKnown ? 2 : 1;
            isKnown = false;
            while (at < end) {
                if (at + 3 <= bytes.length) { const _ = matcher.enter(at); }
                at += 1;
            }
        } else {
            block.tokens.push(bytes[at] as u32);
            block.literals[bytes[at]] += 1;
            at += 1;
        }
        if (block.tokens.length >= 32768 && at < bytes.length) {
            writeBlock(&mut writer, &mut block, bytes[blockStart..at], false);
            blockStart = at;
            block.tokens.clear();
            block.literals = [0; 286];
            block.distances = [0; 30];
        }
    }
    writeBlock(&mut writer, &mut block, bytes[blockStart..], true);
    writer.align();
    return writer.out;
}

// Formats around compressed data

export function adler32(bytes: []u8): u32 {
    let (low, high) = (1 as u32, 0 as u32);
    let at: usize = 0;
    while (at < bytes.length) {
        // As many steps as fit without overflow.
        const end = (at + 5552).min(bytes.length);
        for (const byte of bytes[at..end]) {
            low += *byte as u32;
            high += low;
        }
        low %= 65521;
        high %= 65521;
        at = end;
    }
    return high << 16 | low;
}

// Compress into the format of `.gz` files.
export function gzip(bytes: []u8): Vector<u8> {
    let out = Vector<u8>.from([31, 139, 8, 0, 0, 0, 0, 0, 0, 255]);
    out.append(&deflate(bytes));
    let end = ByteWriter.new();
    end.littleEndian(crc32(bytes));
    end.littleEndian(truncate<u32>(bytes.length));
    out.append(&end.bytes);
    return out;
}

// Restore a `.gz` file, up to `limit` bytes. Files that were joined are
// restored one after the other.
export function gunzip(bytes: []u8, limit: usize): Result<Vector<u8>, CompressError> {
    let out = Vector<u8>.new();
    let rest = bytes;
    while (true) {
        rest = rest[gzipHeader(rest)?..];
        const start = out.length;
        const size = inflateInto(rest, limit - start, &mut out)?;
        let end = ByteReader.new(rest[size..]);
        const checksum = end.littleEndian<u32>().okOr(CompressError.Truncated)?;
        const length = end.littleEndian<u32>().okOr(CompressError.Truncated)?;
        const added = out[start..];
        if (checksum != crc32(added) || length != truncate<u32>(added.length)) { return Err(CompressError.Corrupt); }
        rest = rest[size + 8..];
        if (rest.isEmpty()) { return Ok(out); }
    }
    return Ok(out);
}

// Length of the header of a `.gz` file.
function gzipHeader(bytes: []u8): Result<usize, CompressError> {
    if (bytes.length < 10) { return Err(CompressError.Truncated); }
    if (bytes[0] != 31 || bytes[1] != 139 || bytes[2] != 8 || bytes[3] > 31) { return Err(CompressError.Invalid); }
    const flags = bytes[3];
    let at: usize = 10;
    if ((flags & 4) != 0) {
        if (at + 2 > bytes.length) { return Err(CompressError.Truncated); }
        at += 2 + bytes[at] as usize + bytes[at + 1] as usize * 256;
    }
    // The name of the file and a comment.
    for (const flag of [8 as u8, 16]) {
        if ((flags & *flag) == 0) { continue; }
        while (at < bytes.length && bytes[at] != 0) { at += 1; }
        at += 1;
    }
    if ((flags & 2) != 0) { at += 2; }
    return at <= bytes.length ? Ok(at) : Err(CompressError.Truncated);
}

// Compress into the zlib format, which PNG files and HTTP use.
export function zlib(bytes: []u8): Vector<u8> {
    let out = Vector<u8>.from([0x78, 0x9C]);
    out.append(&deflate(bytes));
    let end = ByteWriter.new();
    end.bigEndian(adler32(bytes));
    out.append(&end.bytes);
    return out;
}

// Restore data in the zlib format, up to `limit` bytes.
export function unzlib(bytes: []u8, limit: usize): Result<Vector<u8>, CompressError> {
    if (bytes.length < 2) { return Err(CompressError.Truncated); }
    const header = bytes[0] as u32 * 256 + bytes[1] as u32;
    if ((bytes[0] & 15) != 8 || header % 31 != 0 || (bytes[1] & 32) != 0) { return Err(CompressError.Invalid); }
    let out = Vector<u8>.new();
    const size = inflateInto(bytes[2..], limit, &mut out)?;
    const checksum = ByteReader.new(bytes[2 + size..]).bigEndian<u32>().okOr(CompressError.Truncated)?;
    return checksum == adler32(&out) ? Ok(out) : Err(CompressError.Corrupt);
}
