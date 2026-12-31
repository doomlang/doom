// Message authentication, passwords, encryption with a shared key, signatures,
// and keys that two sides agree on. The time of these functions does not
// depend on secret values, except for scrypt, whose memory accesses do.
//
// For connections use `std/tls`, and for random keys `secureBytes` from
// `std/random`.
import { Sha256 } from "./hash.dm";

export { checkSignature, ExchangeKey, SigningKey } from "./curve25519.dm";
export { checkPassword, hashPassword, scrypt } from "./password.dm";

// Whether two texts are equal, in a time that does not tell where they differ.
export function constantTimeEquals(left: []u8, right: []u8): bool {
    if (left.length != right.length) { return false; }
    let difference: u8 = 0;
    for (const i of 0..left.length) { difference |= left[i] ^ right[i]; }
    return difference == 0;
}

// Authenticate a message with a secret key: HMAC with SHA-256.
export struct Hmac implements Clone {
    private inner: Sha256;
    private outer: Sha256;

    function new(key: []u8): Hmac {
        let block: [u8; 64] = [0; 64];
        if (key.length > 64) {
            (&mut block)[..32].copyFrom(&Sha256.digest(key));
        } else {
            (&mut block)[..key.length].copyFrom(key);
        }
        let hmac = Hmac { inner: Sha256.new(), outer: Sha256.new() };
        for (const i of 0..64) { block[i] ^= 0x36; }
        hmac.inner.update(&block);
        // From the inner to the outer padding.
        for (const i of 0..64) { block[i] ^= 0x36 ^ 0x5C; }
        hmac.outer.update(&block);
        return hmac;
    }

    // The code of one message. Compare codes with `constantTimeEquals`.
    function sign(key: []u8, message: []u8): [u8; 32] {
        let hmac = Hmac.new(key);
        hmac.update(message);
        return hmac.finish();
    }

    function update(self: &mut Hmac, bytes: []u8): void {
        self.inner.update(bytes);
    }

    function finish(self: Hmac): [u8; 32] {
        let own = self;
        const digest = own.inner.clone().finish();
        own.outer.update(&digest);
        return own.outer.clone().finish();
    }
}

// Fill a key from a password: PBKDF2 with HMAC and SHA-256. Use a random salt
// of 16 bytes for each password, and at least 600000 rounds. To store
// passwords, use `hashPassword`.
@caller
export function keyFromPassword(password: []u8, salt: []u8, rounds: u32, out: []mut u8): void {
    assert(rounds > 0, "at least one round is needed");
    const start = Hmac.new(password);
    let filled: usize = 0;
    let index: u32 = 1;
    while (filled < out.length) {
        let hmac = start.clone();
        hmac.update(salt);
        hmac.update(&[(index >> 24) as u8, (index >> 16 & 255) as u8, (index >> 8 & 255) as u8, (index & 255) as u8]);
        let last = hmac.finish();
        let sum = last;
        for (const _ of 1..rounds) {
            let next = start.clone();
            next.update(&last);
            last = next.finish();
            for (const i of 0..32) { sum[i] ^= last[i]; }
        }
        const count = (out.length - filled).min(32);
        out[filled..filled + count].copyFrom((&sum)[..count]);
        filled += count;
        index += 1;
    }
}

// Fill keys from a secret that is already random: HKDF with SHA-256. The
// purpose separates keys from the same secret. At most 8160 bytes.
@caller
export function deriveKey(secret: []u8, salt: []u8, purpose: []u8, out: []mut u8): void {
    assert(out.length <= 255 * 32, "a derived key has at most 8160 bytes");
    const start = Hmac.new(&Hmac.sign(salt, secret));
    let last = Vector<u8>.new();
    let filled: usize = 0;
    let index: u8 = 1;
    while (filled < out.length) {
        let hmac = start.clone();
        hmac.update(&last);
        hmac.update(purpose);
        hmac.update(&[index]);
        last = Vector.from(&hmac.finish());
        const count = (out.length - filled).min(32);
        out[filled..filled + count].copyFrom(last.asSlice()[..count]);
        filled += count;
        if (filled < out.length) { index += 1; }
    }
}

// Encrypt a message: ChaCha20 and Poly1305, following RFC 8439. The result is
// 16 bytes longer, and detects every change. `extra` is protected against
// changes too, but not part of the result.
//
// Never use a nonce twice with the same key: count messages, or make a new
// key for each.
export function encrypt(key: &[u8; 32], nonce: &[u8; 12], extra: []u8, message: []u8): Vector<u8> {
    let out = Vector.from(message);
    applyStream(key, nonce, 1, out.asMutSlice());
    const tag = authenticate(key, nonce, extra, &out);
    out.append(&tag);
    return out;
}

// Decrypt the result of `encrypt`. Null when the key, nonce, or `extra` are
// different, or someone changed the bytes.
export function decrypt(key: &[u8; 32], nonce: &[u8; 12], extra: []u8, sealed: []u8): Vector<u8> | null {
    if (sealed.length < 16) { return null; }
    const (bytes, tag) = (sealed[..sealed.length - 16], sealed[sealed.length - 16..]);
    if (!constantTimeEquals(&authenticate(key, nonce, extra, bytes), tag)) { return null; }
    let out = Vector.from(bytes);
    applyStream(key, nonce, 1, out.asMutSlice());
    return Some(out);
}

function word(bytes: []u8, at: usize): u32 {
    return bytes[at] as u32 | bytes[at + 1] as u32 << 8 | bytes[at + 2] as u32 << 16 | bytes[at + 3] as u32 << 24;
}

// Four blocks at once, one in each lane.
type Lanes = simd<u32, 4>;

function quarter(state: &mut [Lanes; 16], a: usize, b: usize, c: usize, d: usize): void {
    state[a] += state[b];
    state[d] = turned(state[d] ^ state[a], 16);
    state[c] += state[d];
    state[b] = turned(state[b] ^ state[c], 12);
    state[a] += state[b];
    state[d] = turned(state[d] ^ state[a], 8);
    state[c] += state[d];
    state[b] = turned(state[b] ^ state[c], 7);
}

function turned(value: Lanes, count: u32): Lanes {
    return value.shiftLeft(count) | value.shiftRight(32 - count);
}

// The key stream of four blocks from a counter on.
function keyStream(key: &[u8; 32], nonce: &[u8; 12], counter: u32): [u32; 64] {
    let start: [Lanes; 16] = [Lanes.splat(0); 16];
    const constants: [u32; 4] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574];
    for (const i of 0..4) { start[i] = Lanes.splat(constants[i]); }
    for (const i of 0..8) { start[4 + i] = Lanes.splat(word(key, i as usize * 4)); }
    start[12] = Lanes.splat(counter) + Lanes.load([0, 1, 2, 3]);
    for (const i of 0..3) { start[13 + i] = Lanes.splat(word(nonce, i as usize * 4)); }
    let state = start;
    for (const _ of 0..10) {
        quarter(&mut state, 0, 4, 8, 12);
        quarter(&mut state, 1, 5, 9, 13);
        quarter(&mut state, 2, 6, 10, 14);
        quarter(&mut state, 3, 7, 11, 15);
        quarter(&mut state, 0, 5, 10, 15);
        quarter(&mut state, 1, 6, 11, 12);
        quarter(&mut state, 2, 7, 8, 13);
        quarter(&mut state, 3, 4, 9, 14);
    }
    let out: [u32; 64] = [0; 64];
    for (const i of 0..16) {
        const lanes = state[i] + start[i];
        for (const block of 0..4) { out[block * 16 + i] = lanes.lane(block as usize); }
    }
    return out;
}

function applyStream(key: &[u8; 32], nonce: &[u8; 12], first: u32, bytes: []mut u8): void {
    let counter = first;
    let at: usize = 0;
    while (at < bytes.length) {
        const stream = keyStream(key, nonce, counter);
        const count = (bytes.length - at).min(256);
        const part = bytes[at..at + count];
        for (const i of 0..count) { part[i] ^= (stream[i / 4] >> (i % 4 * 8) & 255) as u8; }
        at += count;
        if (at < bytes.length) { counter += 4; }
    }
}

// The Poly1305 tag of the extra and the encrypted bytes.
function authenticate(key: &[u8; 32], nonce: &[u8; 12], extra: []u8, bytes: []u8): [u8; 16] {
    const stream = keyStream(key, nonce, 0);
    let own: [u32; 8] = [0; 8];
    (&mut own).copyFrom((&stream)[..8]);
    let state = Poly1305.new(&own);
    state.padded(extra);
    state.padded(bytes);
    let lengths: [u8; 16] = [0; 16];
    for (const i of 0..8) {
        lengths[i] = (extra.length as u64 >> (i * 8) & 255) as u8;
        lengths[8 + i] = (bytes.length as u64 >> (i * 8) & 255) as u8;
    }
    state.block(&lengths);
    return state.finish(&own);
}

const LIMB: u64 = 0x3FFFFFF;

// Sums modulo 2^130 - 5, in five parts of 26 bits.
struct Poly1305 {
    factor: [u64; 5];
    sum: [u64; 5];

    function new(key: &[u32; 8]): Poly1305 {
        const (a, b, c, d) = (key[0] as u64, key[1] as u64, key[2] as u64, key[3] as u64);
        return Poly1305 {
            factor: [
                a & 0x3FFFFFF, (a >> 26 | b << 6) & 0x3FFFF03, (b >> 20 | c << 12) & 0x3FFC0FF, (c >> 14 | d << 18) & 0x3F03FFF,
                d >> 8 & 0x00FFFFF,
            ],
            sum: [0; 5],
        };
    }

    // Add bytes, with zeros up to a whole block.
    function padded(self: &mut Poly1305, bytes: []u8): void {
        let rest = bytes;
        while (rest.length >= 16) {
            self.block(rest[..16]);
            rest = rest[16..];
        }
        if (rest.isEmpty()) { return; }
        let last: [u8; 16] = [0; 16];
        (&mut last)[..rest.length].copyFrom(rest);
        self.block(&last);
    }

    function block(self: &mut Poly1305, bytes: []u8): void {
        const (a, b, c, d) = (word(bytes, 0) as u64, word(bytes, 4) as u64, word(bytes, 8) as u64, word(bytes, 12) as u64);
        const r = self.factor;
        const (r0, r1, r2, r3, r4) = (r[0], r[1], r[2], r[3], r[4]);
        const h0 = self.sum[0] + (a & LIMB);
        const h1 = self.sum[1] + ((a >> 26 | b << 6) & LIMB);
        const h2 = self.sum[2] + ((b >> 20 | c << 12) & LIMB);
        const h3 = self.sum[3] + ((c >> 14 | d << 18) & LIMB);
        const h4 = self.sum[4] + (d >> 8 | 1 << 24);
        const (s1, s2, s3, s4) = (r1 * 5, r2 * 5, r3 * 5, r4 * 5);
        self.carry([
            h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1, h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2,
            h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3, h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4,
            h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0,
        ]);
    }

    private function carry(self: &mut Poly1305, parts: [u64; 5]): void {
        let carry: u64 = 0;
        for (const i of 0..5) {
            const value = parts[i] + carry;
            self.sum[i] = value & LIMB;
            carry = value >> 26;
        }
        self.sum[0] += carry * 5;
        self.sum[1] += self.sum[0] >> 26;
        self.sum[0] &= LIMB;
    }

    function finish(self: &mut Poly1305, key: &[u32; 8]): [u8; 16] {
        for (const _ of 0..2) { self.carry(self.sum); }
        // Subtract 2^130 - 5 when the sum is not below it, without a branch.
        let reduced = self.sum;
        let carry: u64 = 5;
        for (const i of 0..5) {
            const value = reduced[i] + carry;
            reduced[i] = value & LIMB;
            carry = value >> 26;
        }
        for (const i of 0..5) { self.sum[i] = self.sum[i] * (1 - carry) + reduced[i] * carry; }
        const h = self.sum;
        const words: [u64; 4] = [h[0] | h[1] << 26, h[1] >> 6 | h[2] << 20, h[2] >> 12 | h[3] << 14, h[3] >> 18 | h[4] << 8];
        let out: [u8; 16] = [0; 16];
        carry = 0;
        for (const i of 0..4) {
            const value = (words[i] & 0xFFFFFFFF) + key[4 + i] as u64 + carry;
            for (const j of 0..4) { out[i * 4 + j] = (value >> (j * 8) & 255) as u8; }
            carry = value >> 32;
        }
        return out;
    }
}
