// Checksums and cryptographic digests.
import { truncate, wrappingAdd, wrappingMul } from "./core/intrinsics.dm";
import { wordAt } from "./core/text.dm";

// CRC-32 with the polynomial used by zip and png.
export function crc32(bytes: []u8): u32 {
    let value: u32 = 0xFFFFFFFF;
    let rest = bytes;
    // Eight bytes at a time, each with the table for its place.
    while (rest.length >= 8) {
        const word = value ^ (rest[0] as u32 | rest[1] as u32 << 8 | rest[2] as u32 << 16 | rest[3] as u32 << 24);
        value = CRC[7][(word & 255) as usize] ^ CRC[6][(word >> 8 & 255) as usize]
            ^ CRC[5][(word >> 16 & 255) as usize] ^ CRC[4][(word >> 24) as usize]
            ^ CRC[3][rest[4]] ^ CRC[2][rest[5]] ^ CRC[1][rest[6]] ^ CRC[0][rest[7]];
        rest = rest[8..];
    }
    for (const byte of rest) { value = value >> 8 ^ CRC[0][((value ^ *byte as u32) & 255) as usize]; }
    return ~value;
}

const CRC: [[u32; 256]; 8] = comptime {
    let tables: [[u32; 256]; 8] = [[0; 256]; 8];
    for (const i of 0..256) {
        let value = i as u32;
        for (const _ of 0..8) { value = (value & 1) == 1 ? value >> 1 ^ 0xEDB88320 : value >> 1; }
        tables[0][i] = value;
    }
    for (const place of 1..8) {
        for (const i of 0..256) {
            const last = tables[place - 1][i];
            tables[place][i] = last >> 8 ^ tables[0][(last & 255) as usize];
        }
    }
    tables
};

// A fast 128-bit hash that recognizes contents, such as files in a cache. It
// offers no protection against data that somebody chose to collide, and the
// result depends on the byte order of the machine.
export struct Fingerprint implements Clone {
    private low: u64;
    private high: u64;

    function new(): Fingerprint {
        return Fingerprint { low: 0x243F6A8885A308D3, high: 0x13198A2E03707344 };
    }

    // Add a sequence of bytes. How they are divided into calls matters.
    function update(self: &mut Fingerprint, bytes: []u8): void {
        self.add(bytes.length as u64, 0xA4093822299F31D0);
        let at: usize = 0;
        while (bytes.length - at >= 16) {
            self.add(wordAt(bytes, at), wordAt(bytes, at + 8));
            at += 16;
        }
        if (at == bytes.length) { return; }
        let rest: [u8; 16] = [0; 16];
        for (const i of at..bytes.length) { rest[i - at] = bytes[i]; }
        self.add(wordAt(&rest, 0), wordAt(&rest, 8));
    }

    private function add(self: &mut Fingerprint, first: u64, second: u64): void {
        const low = fold(self.low ^ first, second ^ 0x082EFA98EC4E6C89);
        self.high = wrappingAdd(fold(self.high ^ second, first ^ 0x452821E638D01377), self.low);
        self.low = low;
    }

    function finish(self: &Fingerprint): [u64; 2] {
        return [fold(self.low ^ 0xBE5466CF34E90C6C, self.high ^ 0xC0AC29B7C97C50DD), fold(self.high, 0x9E3779B97F4A7C15) ^ self.low];
    }
}

// Both halves of the product.
function fold(left: u64, right: u64): u64 {
    const product = wrappingMul(left as u128, right as u128);
    return truncate<u64, u128>(product) ^ (product >> 64) as u64;
}

const ROUNDS: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

// Incremental SHA-256.
export struct Sha256 implements Clone {
    private state: [u32; 8];
    private block: [u8; 64];
    private filled: usize;
    private total: u64;

    function new(): Sha256 {
        return Sha256 {
            state: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
            ],
            block: [0; 64],
            filled: 0,
            total: 0,
        };
    }

    // The digest of one message.
    function digest(bytes: []u8): [u8; 32] {
        let hash = Sha256.new();
        hash.update(bytes);
        return hash.finish();
    }

    function update(self: &mut Sha256, bytes: []u8): void {
        self.total += bytes.length as u64;
        for (const byte of bytes) {
            self.block[self.filled] = *byte;
            self.filled += 1;
            if (self.filled == 64) { self.compress(); }
        }
    }

    function finish(self: Sha256): [u8; 32] {
        let hash = self;
        const bits = hash.total * 8;
        hash.update(&[0x80 as u8]);
        while (hash.filled != 56) { hash.update(&[0 as u8]); }
        for (const i of 0..8) { hash.block[56 + i] = (bits >> (56 - i * 8) & 255) as u8; }
        hash.compress();
        let out: [u8; 32] = [0; 32];
        for (const i of 0..32) { out[i] = (hash.state[i / 4] >> (24 - i % 4 * 8) & 255) as u8; }
        return out;
    }

    private function compress(self: &mut Sha256): void {
        let w: [u32; 64] = [0; 64];
        for (const i of 0..64) { w[i / 4] = w[i / 4] << 8 | self.block[i] as u32; }
        for (const i of 16..64) {
            const (x, y) = (w[i - 15], w[i - 2]);
            const low = x.rotateRight(7) ^ x.rotateRight(18) ^ x >> 3;
            const high = y.rotateRight(17) ^ y.rotateRight(19) ^ y >> 10;
            w[i] = wrappingAdd(wrappingAdd(w[i - 16], low), wrappingAdd(w[i - 7], high));
        }
        let v = self.state;
        for (const i of 0..64) {
            const big = v[4].rotateRight(6) ^ v[4].rotateRight(11) ^ v[4].rotateRight(25);
            const choice = v[4] & v[5] ^ ~v[4] & v[6];
            const first = wrappingAdd(wrappingAdd(wrappingAdd(v[7], big), wrappingAdd(choice, ROUNDS[i])), w[i]);
            const small = v[0].rotateRight(2) ^ v[0].rotateRight(13) ^ v[0].rotateRight(22);
            const majority = v[0] & v[1] ^ v[0] & v[2] ^ v[1] & v[2];
            const second = wrappingAdd(small, majority);
            v = [wrappingAdd(first, second), v[0], v[1], v[2], wrappingAdd(v[3], first), v[4], v[5], v[6]];
        }
        for (const i of 0..8) { self.state[i] = wrappingAdd(self.state[i], v[i]); }
        self.filled = 0;
    }
}
