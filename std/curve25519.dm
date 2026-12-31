// Signatures and shared keys with public keys: Ed25519 from RFC 8032 and
// X25519 from RFC 7748. `std/crypto` exports what programs need. The time of
// functions with secrets does not depend on them.
import { constantTimeEquals } from "./crypto.dm";
import { Sha512 } from "./hash.dm";
import { IoError } from "./os.dm";
import { secureBytes } from "./random.dm";

// Numbers modulo 2^255 - 19, in five parts of 51 bits. The parts can be
// slightly larger until `toBytes` reduces them.
type Field = [u64; 5];

const LOW: u64 = 0x7FFFFFFFFFFFF;
const ZERO: Field = [0, 0, 0, 0, 0];
const ONE: Field = [1, 0, 0, 0, 0];
// The number d of the curve, d * 2, and a square root of -1.
const D: Field = [929955233495203, 466365720129213, 1662059464998953, 2033849074728123, 1442794654840575];
const D2: Field = [1859910466990425, 932731440258426, 1072319116312658, 1815898335770999, 633789495995903];
const ROOT: Field = [1718705420411056, 234908883556509, 2233514472574048, 2117202627021982, 765476049583133];

function carried(parts: Field): Field {
    let out = parts;
    let carry: u64 = 0;
    for (const i of 0..5) {
        const value = out[i] + carry;
        out[i] = value & LOW;
        carry = value >> 51;
    }
    out[0] += carry * 19;
    return out;
}

function plus(a: &Field, b: &Field): Field {
    return [a[0] + b[0], a[1] + b[1], a[2] + b[2], a[3] + b[3], a[4] + b[4]];
}

function minus(a: &Field, b: &Field): Field {
    // Adding a multiple of the modulus keeps the parts positive.
    const (first, other) = (0x1FFFFFFFFFFFB4 as u64, 0x1FFFFFFFFFFFFC as u64);
    return carried([a[0] + first - b[0], a[1] + other - b[1], a[2] + other - b[2], a[3] + other - b[3], a[4] + other - b[4]]);
}

function times(a: &Field, b: &Field): Field {
    const (a0, a1, a2, a3, a4) = (a[0] as u128, a[1] as u128, a[2] as u128, a[3] as u128, a[4] as u128);
    const (b0, b1, b2, b3, b4) = (b[0] as u128, b[1] as u128, b[2] as u128, b[3] as u128, b[4] as u128);
    const (c1, c2, c3, c4) = (b1 * 19, b2 * 19, b3 * 19, b4 * 19);
    return folded(
        a0 * b0 + a1 * c4 + a2 * c3 + a3 * c2 + a4 * c1,
        a0 * b1 + a1 * b0 + a2 * c4 + a3 * c3 + a4 * c2,
        a0 * b2 + a1 * b1 + a2 * b0 + a3 * c4 + a4 * c3,
        a0 * b3 + a1 * b2 + a2 * b1 + a3 * b0 + a4 * c4,
        a0 * b4 + a1 * b3 + a2 * b2 + a3 * b1 + a4 * b0,
    );
}

function square(a: &Field): Field {
    const (a0, a1, a2, a3, a4) = (a[0] as u128, a[1] as u128, a[2] as u128, a[3] as u128, a[4] as u128);
    const (d0, d1, d2) = (a0 * 2, a1 * 2, a2 * 2);
    const (c3, c4) = (a3 * 19, a4 * 19);
    return folded(
        a0 * a0 + d1 * c4 + d2 * c3, d0 * a1 + d2 * c4 + a3 * c3, d0 * a2 + a1 * a1 + a3 * 2 * c4,
        d0 * a3 + d1 * a2 + a4 * c4, d0 * a4 + d1 * a3 + a2 * a2,
    );
}

function folded(r0: u128, r1: u128, r2: u128, r3: u128, r4: u128): Field {
    const low = LOW as u128;
    const s1 = r1 + (r0 >> 51);
    const s2 = r2 + (s1 >> 51);
    const s3 = r3 + (s2 >> 51);
    const s4 = r4 + (s3 >> 51);
    const s0 = (r0 & low) + (s4 >> 51) * 19;
    return [(s0 & low) as u64, (s1 & low) as u64 + (s0 >> 51) as u64, (s2 & low) as u64, (s3 & low) as u64, (s4 & low) as u64];
}

function squares(a: &Field, count: u32): Field {
    let out = square(a);
    for (const _ of 1..count) { out = square(&out); }
    return out;
}

// a^(2^250 - 1) and a^11, from which both powers below start.
function longPower(a: &Field): (Field, Field) {
    const a2 = square(a);
    const a9 = times(&squares(&a2, 2), a);
    const a11 = times(&a9, &a2);
    const p5 = times(&square(&a11), &a9);
    const p10 = times(&squares(&p5, 5), &p5);
    const p20 = times(&squares(&p10, 10), &p10);
    const p40 = times(&squares(&p20, 20), &p20);
    const p50 = times(&squares(&p40, 10), &p10);
    const p100 = times(&squares(&p50, 50), &p50);
    const p200 = times(&squares(&p100, 100), &p100);
    return (times(&squares(&p200, 50), &p50), a11);
}

// 1 / a, or 0 for 0.
function inverse(a: &Field): Field {
    const (long, a11) = longPower(a);
    return times(&squares(&long, 5), &a11);
}

// a^((p - 5) / 8), the step to a square root.
function rootPower(a: &Field): Field {
    const (long, _) = longPower(a);
    return times(&squares(&long, 2), a);
}

function wordAt(bytes: []u8, at: usize): u64 {
    let value: u64 = 0;
    for (const i of 0..8) { value |= bytes[at + i as usize] as u64 << (i * 8); }
    return value;
}

function writeWords(words: &[u64; 4]): [u8; 32] {
    let out: [u8; 32] = [0; 32];
    for (const i of 0..32) { out[i] = (words[i / 8] >> (i % 8 * 8) & 255) as u8; }
    return out;
}

// Read 32 bytes, without the highest bit.
function fromBytes(bytes: []u8): Field {
    const (a, b, c, d) = (wordAt(bytes, 0), wordAt(bytes, 8), wordAt(bytes, 16), wordAt(bytes, 24));
    return [a & LOW, (a >> 51 | b << 13) & LOW, (b >> 38 | c << 26) & LOW, (c >> 25 | d << 39) & LOW, d >> 12 & LOW];
}

function toBytes(a: &Field): [u8; 32] {
    const h = carried(carried(*a));
    // One more modulus fits when adding 19 overflows.
    let carry: u64 = 19;
    for (const i of 0..5) { carry = (h[i] + carry) >> 51; }
    let r = h;
    carry *= 19;
    for (const i of 0..5) {
        const value = r[i] + carry;
        r[i] = value & LOW;
        carry = value >> 51;
    }
    return writeWords(&[r[0] | (r[1] & 0x1FFF) << 51, r[1] >> 13 | (r[2] & 0x3FFFFFF) << 38, r[2] >> 26 | (r[3] & 0x7FFFFFFFFF) << 25, r[3] >> 39 | r[4] << 12]);
}

function isSame(a: &Field, b: &Field): bool { return constantTimeEquals(&toBytes(a), &toBytes(b)); }

// Swap two numbers when `swap` is 1, without a branch.
function swapIf(a: &mut Field, b: &mut Field, swap: u64): void {
    const mask = (~swap).wrappingAdd(1);
    for (const i of 0..5) {
        const difference = (a[i] ^ b[i]) & mask;
        a[i] ^= difference;
        b[i] ^= difference;
    }
}

// Points of the curve

// A point as (x / z, y / z), with t = x * y / z.
struct Point {
    x: Field;
    y: Field;
    z: Field;
    t: Field;
}

// A point prepared for being added: y + x, y - x, z * 2, and t * d * 2.
struct Addend {
    sum: Field;
    difference: Field;
    z: Field;
    t: Field;
}

const BASE: Point = Point {
    x: [1738742601995546, 1146398526822698, 2070867633025821, 562264141797630, 587772402128613],
    y: [1801439850948184, 1351079888211148, 450359962737049, 900719925474099, 1801439850948198],
    z: [1, 0, 0, 0, 0],
    t: [1841354044333475, 16398895984059, 755974180946558, 900171276175154, 1821297809914039],
};

const NOWHERE: Point = Point { x: [0, 0, 0, 0, 0], y: [1, 0, 0, 0, 0], z: [1, 0, 0, 0, 0], t: [0, 0, 0, 0, 0] };

function prepared(p: &Point): Addend {
    return Addend { sum: plus(&p.y, &p.x), difference: minus(&p.y, &p.x), z: plus(&p.z, &p.z), t: times(&p.t, &D2) };
}

function added(p: &Point, q: &Addend): Point {
    const a = times(&minus(&p.y, &p.x), &q.difference);
    const b = times(&plus(&p.y, &p.x), &q.sum);
    const c = times(&p.t, &q.t);
    const d = times(&p.z, &q.z);
    const (e, f, g, h) = (minus(&b, &a), minus(&d, &c), plus(&d, &c), plus(&b, &a));
    return Point { x: times(&e, &f), y: times(&g, &h), z: times(&f, &g), t: times(&e, &h) };
}

function doubled(p: &Point): Point {
    const (a, b, zz) = (square(&p.x), square(&p.y), square(&p.z));
    const h = plus(&a, &b);
    const e = minus(&h, &square(&plus(&p.x, &p.y)));
    const g = minus(&a, &b);
    const f = plus(&plus(&zz, &zz), &g);
    return Point { x: times(&e, &f), y: times(&g, &h), z: times(&f, &g), t: times(&e, &h) };
}

// The point times 0 to 15.
function multiples(p: &Point): [Addend; 16] {
    const step = prepared(p);
    let table: [Addend; 16] = [prepared(&NOWHERE); 16];
    let last = *p;
    for (const i of 1..16) {
        table[i] = prepared(&last);
        last = added(&last, &step);
    }
    return table;
}

// Read the whole table, so that the memory does not tell the index.
function selected(table: &[Addend; 16], index: u64): Addend {
    let out = Addend { sum: ZERO, difference: ZERO, z: ZERO, t: ZERO };
    for (const i of 0..16) {
        // All bits when both are equal.
        const mask = (i as u64 ^ index).wrappingSub(1) >> 63;
        const keep = (~mask).wrappingAdd(1);
        for (const k of 0..5) {
            out.sum[k] |= table[i].sum[k] & keep;
            out.difference[k] |= table[i].difference[k] & keep;
            out.z[k] |= table[i].z[k] & keep;
            out.t[k] |= table[i].t[k] & keep;
        }
    }
    return out;
}

function digit(words: &[u64; 4], index: usize): u64 { return words[index / 16] >> (index % 16 * 4) as u64 & 15; }

// The base point times a secret number.
function timesBase(number: &[u64; 4]): Point {
    const table = multiples(&BASE);
    let out = NOWHERE;
    for (const i of (0..64 as usize).reverse()) {
        for (const _ of 0..4) { out = doubled(&out); }
        out = added(&out, &selected(&table, digit(number, i)));
    }
    return out;
}

function encoded(p: &Point): [u8; 32] {
    const scale = inverse(&p.z);
    let out = toBytes(&times(&p.y, &scale));
    out[31] |= (toBytes(&times(&p.x, &scale))[0] & 1) << 7;
    return out;
}

function decoded(bytes: []u8): Point | null {
    const y = fromBytes(bytes);
    // Every point has one form.
    let own = toBytes(&y);
    own[31] |= bytes[31] & 0x80;
    if (!constantTimeEquals(&own, bytes)) { return null; }
    const yy = square(&y);
    const (u, v) = (minus(&yy, &ONE), plus(&times(&yy, &D), &ONE));
    const v3 = times(&square(&v), &v);
    let x = times(&times(&u, &v3), &rootPower(&times(&u, &times(&square(&v3), &v))));
    const check = times(&v, &square(&x));
    if (!isSame(&check, &u)) {
        if (!isSame(&check, &minus(&ZERO, &u))) { return null; }
        x = times(&x, &ROOT);
    }
    const isOdd = toBytes(&x)[0] & 1;
    const wanted = bytes[31] >> 7;
    if (wanted == 1 && isSame(&x, &ZERO)) { return null; }
    if (isOdd != wanted) { x = minus(&ZERO, &x); }
    return Point { x: x, y: y, z: ONE, t: times(&x, &y) };
}

// Numbers modulo the order of the base point

const ORDER: [u64; 4] = [0x5812631a5cf5d3ed, 0x14def9dea2f79cd6, 0, 0x1000000000000000];

// The rest of dividing 512 bits by the order, one bit after the other. This
// takes the same time for all numbers.
function reduced(words: &[u64; 8]): [u64; 4] {
    let rest: [u64; 4] = [0; 4];
    for (const at of (0..512 as usize).reverse()) {
        let carry = words[at / 64] >> (at % 64) as u64 & 1;
        for (const i of 0..4) {
            const next = rest[i] >> 63;
            rest[i] = rest[i] << 1 | carry;
            carry = next;
        }
        const (less, borrow) = lessOrder(&rest);
        // Keep the difference unless it is negative.
        const mask = borrow.wrappingSub(1);
        for (const i of 0..4) { rest[i] = rest[i] & ~mask | less[i] & mask; }
    }
    return rest;
}

// The difference to the order, and 1 when it is negative.
function lessOrder(words: &[u64; 4]): ([u64; 4], u64) {
    let out: [u64; 4] = [0; 4];
    let borrow: u64 = 0;
    for (const i of 0..4) {
        const value = (1 as u128 << 64) + words[i] as u128 - ORDER[i] as u128 - borrow as u128;
        out[i] = (value & 0xFFFFFFFFFFFFFFFF) as u64;
        borrow = 1 - (value >> 64) as u64;
    }
    return (out, borrow);
}

function wordsOf<const N: usize>(bytes: []u8): [u64; N] {
    let out: [u64; N] = [0; N];
    for (const i of 0..N) { out[i] = wordAt(bytes, i * 8); }
    return out;
}

// a * b + c
function combined(a: &[u64; 4], b: &[u64; 4], c: &[u64; 4]): [u64; 4] {
    let out: [u64; 8] = [0; 8];
    for (const i of 0..4) { out[i] = c[i]; }
    for (const i of 0..4) {
        let carry: u128 = 0;
        for (const k of 0..4) {
            const value = a[i] as u128 * b[k] as u128 + out[i + k] as u128 + carry;
            out[i + k] = (value & 0xFFFFFFFFFFFFFFFF) as u64;
            carry = value >> 64;
        }
        for (const k of i + 4..8) {
            const value = out[k] as u128 + carry;
            out[k] = (value & 0xFFFFFFFFFFFFFFFF) as u64;
            carry = value >> 64;
        }
    }
    return reduced(&out);
}

// Signatures

// A key that signs messages. Others check them with its public key.
export struct SigningKey {
    private seed: [u8; 32];
    private scalar: [u64; 4];
    private prefix: [u8; 32];
    private public: [u8; 32];

    // A new random key.
    function new(): Result<SigningKey, IoError> {
        let seed: [u8; 32] = [0; 32];
        secureBytes(&mut seed)?;
        return Ok(SigningKey.fromSecret(&seed));
    }

    // The key that belongs to 32 secret bytes, which must be random.
    function fromSecret(secret: &[u8; 32]): SigningKey {
        let long = Sha512.digest(secret);
        long[0] &= 248;
        long[31] = long[31] & 127 | 64;
        const scalar = wordsOf<4>((&long)[..32]);
        let prefix: [u8; 32] = [0; 32];
        (&mut prefix).copyFrom((&long)[32..]);
        return SigningKey { seed: *secret, scalar: scalar, prefix: prefix, public: encoded(&timesBase(&scalar)) };
    }

    // The bytes to keep secret, for `fromSecret`.
    function secret(self: &SigningKey): [u8; 32] { return self.seed; }

    // The bytes that others need for `checkSignature`.
    function publicKey(self: &SigningKey): [u8; 32] { return self.public; }

    function sign(self: &SigningKey, message: []u8): [u8; 64] {
        let state = Sha512.new();
        state.update(&self.prefix);
        state.update(message);
        const once = reduced(&wordsOf<8>(&state.finish()));
        const point = encoded(&timesBase(&once));
        const s = writeWords(&combined(&challenge(&point, &self.public, message), &self.scalar, &once));
        let out: [u8; 64] = [0; 64];
        (&mut out)[..32].copyFrom(&point);
        (&mut out)[32..].copyFrom(&s);
        return out;
    }
}

function challenge(point: []u8, public: []u8, message: []u8): [u64; 4] {
    let state = Sha512.new();
    state.update(point);
    state.update(public);
    state.update(message);
    return reduced(&wordsOf<8>(&state.finish()));
}

// Whether the owner of a public key signed exactly this message.
export function checkSignature(publicKey: []u8, message: []u8, signature: []u8): bool {
    if (publicKey.length != 32 || signature.length != 64) { return false; }
    const s = wordsOf<4>(signature[32..]);
    // Every signature has one form.
    if (lessOrder(&s).1 == 0) { return false; }
    const key = decoded(publicKey);
    if (key == null) { return false; }
    const negative = Point { x: minus(&ZERO, &key!.x), y: key!.y, z: key!.z, t: minus(&ZERO, &key!.t) };
    const number = challenge(signature[..32], publicKey, message);
    const (base, other) = (multiples(&BASE), multiples(&negative));
    let out = NOWHERE;
    // Nothing here is secret, so zeros can be skipped.
    for (const i of (0..64 as usize).reverse()) {
        for (const _ of 0..4) { out = doubled(&out); }
        const (left, right) = (digit(&s, i), digit(&number, i));
        if (left != 0) { out = added(&out, &base[left]); }
        if (right != 0) { out = added(&out, &other[right]); }
    }
    return constantTimeEquals(&encoded(&out), signature[..32]);
}

// Shared keys

// A key with which two sides agree on a secret. Each side sends its public
// key, and both get the same result from `agree`.
export struct ExchangeKey {
    private scalar: [u8; 32];

    // A new random key.
    function new(): Result<ExchangeKey, IoError> {
        let secret: [u8; 32] = [0; 32];
        secureBytes(&mut secret)?;
        return Ok(ExchangeKey.fromSecret(&secret));
    }

    // The key that belongs to 32 secret bytes, which must be random.
    function fromSecret(secret: &[u8; 32]): ExchangeKey { return ExchangeKey { scalar: *secret }; }

    // The bytes to keep secret, for `fromSecret`.
    function secret(self: &ExchangeKey): [u8; 32] { return self.scalar; }

    function publicKey(self: &ExchangeKey): [u8; 32] {
        let base: [u8; 32] = [0; 32];
        base[0] = 9;
        return ladder(&self.scalar, &base);
    }

    // The secret that both sides share, or null when the other public key is
    // not a proper one. Do not use the result as a key: pass it to
    // `deriveKey`, with both public keys as a part of the purpose. This does
    // not tell who the other side is.
    function agree(self: &ExchangeKey, other: []u8): [u8; 32] | null {
        if (other.length != 32) { return null; }
        const shared = ladder(&self.scalar, other);
        const nothing: [u8; 32] = [0; 32];
        return constantTimeEquals(&shared, &nothing) ? null : Some(shared);
    }
}

function ladder(secret: &[u8; 32], point: []u8): [u8; 32] {
    let bits = *secret;
    bits[0] &= 248;
    bits[31] = bits[31] & 127 | 64;
    const x = fromBytes(point);
    let (x2, z2, x3, z3) = (ONE, ZERO, x, ONE);
    let swap: u64 = 0;
    for (const at of (0..255 as usize).reverse()) {
        const bit = (bits[at / 8] >> (at % 8) as u8 & 1) as u64;
        swapIf(&mut x2, &mut x3, swap ^ bit);
        swapIf(&mut z2, &mut z3, swap ^ bit);
        swap = bit;
        const (a, b) = (plus(&x2, &z2), minus(&x2, &z2));
        const (aa, bb) = (square(&a), square(&b));
        const e = minus(&aa, &bb);
        const da = times(&minus(&x3, &z3), &a);
        const cb = times(&plus(&x3, &z3), &b);
        x3 = square(&plus(&da, &cb));
        z3 = times(&x, &square(&minus(&da, &cb)));
        x2 = times(&aa, &bb);
        z2 = times(&e, &plus(&aa, &times(&e, &[121665, 0, 0, 0, 0])));
    }
    swapIf(&mut x2, &mut x3, swap);
    swapIf(&mut z2, &mut z3, swap);
    return toBytes(&times(&x2, &inverse(&z2)));
}
