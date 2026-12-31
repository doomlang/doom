// Storing passwords, and keys from passwords with scrypt from RFC 7914.
// `std/crypto` exports what programs need.
import { decode, encode } from "./base64.dm";
import { constantTimeEquals, keyFromPassword } from "./crypto.dm";
import { IoError } from "./os.dm";
import { secureBytes } from "./random.dm";

// Fill a key from a password with scrypt. The work takes
// `128 * blockSize << logarithm` bytes of memory, which makes guessing
// expensive, and repeats `rounds` times. To store passwords, use
// `hashPassword`.
@caller
export function scrypt(password: []u8, salt: []u8, logarithm: u32, blockSize: u32, rounds: u32, out: []mut u8): void {
    const isPossible = logarithm >= 1 && logarithm <= 24 && blockSize >= 1 && blockSize <= 64 && rounds >= 1 && rounds <= 64;
    assert(isPossible, "scrypt cannot use these limits");
    const words = blockSize as usize * 32;
    let bytes = Vector<u8>.new();
    bytes.resize(words * 4 * rounds as usize, 0);
    keyFromPassword(password, salt, 1, bytes.asMutSlice());
    const count = 1 as usize << logarithm;
    let memory = Vector<u32>.new();
    memory.resize(words * count, 0);
    let (block, spare) = (Vector<u32>.new(), Vector<u32>.new());
    block.resize(words, 0);
    spare.resize(words, 0);
    for (const round of 0..rounds as usize) {
        const part = bytes.asMutSlice()[round * words * 4..(round + 1) * words * 4];
        for (const i of 0..words) {
            let value: u32 = 0;
            for (const k of 0..4) { value |= part[i * 4 + k as usize] as u32 << (k * 8); }
            block[i] = value;
        }
        for (const i of 0..count) {
            memory.asMutSlice()[i * words..(i + 1) * words].copyFrom(&block);
            mix(block.asMutSlice(), spare.asMutSlice());
        }
        for (const _ of 0..count) {
            const at = (block[words - 16] as usize & (count - 1)) * words;
            const other = memory.asSlice()[at..at + words];
            const own = block.asMutSlice();
            for (const i of 0..own.length) { own[i] ^= other[i]; }
            mix(own, spare.asMutSlice());
        }
        for (const i of 0..words) {
            for (const k of 0..4) { part[i * 4 + k as usize] = (block[i] >> (k * 8) & 255) as u8; }
        }
    }
    keyFromPassword(password, &bytes, 1, out);
}

// Mix parts of 64 bytes, each with the one before, and move those at odd
// positions behind the others.
function mix(block: []mut u32, spare: []mut u32): void {
    let state: [u32; 16] = [0; 16];
    (&mut state).copyFrom(block[block.length - 16..]);
    const half = block.length / 32;
    for (const i of 0..half * 2) {
        const part = block[i * 16..(i + 1) * 16];
        for (const k of 0..16 as usize) { state[k] ^= part[k]; }
        salsa(&mut state);
        const at = (i / 2 + i % 2 * half) * 16;
        spare[at..at + 16].copyFrom(&state);
    }
    block.copyFrom(spare);
}

function quarter(x: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize): void {
    x[b] ^= x[a].wrappingAdd(x[d]).rotateLeft(7);
    x[c] ^= x[b].wrappingAdd(x[a]).rotateLeft(9);
    x[d] ^= x[c].wrappingAdd(x[b]).rotateLeft(13);
    x[a] ^= x[d].wrappingAdd(x[c]).rotateLeft(18);
}

// Eight rounds of Salsa20.
function salsa(state: &mut [u32; 16]): void {
    let x = *state;
    for (const _ of 0..4) {
        quarter(&mut x, 0, 4, 8, 12);
        quarter(&mut x, 5, 9, 13, 1);
        quarter(&mut x, 10, 14, 2, 6);
        quarter(&mut x, 15, 3, 7, 11);
        quarter(&mut x, 0, 1, 2, 3);
        quarter(&mut x, 5, 6, 7, 4);
        quarter(&mut x, 10, 11, 8, 9);
        quarter(&mut x, 15, 12, 13, 14);
    }
    for (const i of 0..16) { state[i] = state[i].wrappingAdd(x[i]); }
}

function unpadded(bytes: []u8): String { return encode(bytes).replace("=", ""); }

// Text to store instead of a password, for `checkPassword`. It contains a
// random salt and the limits of scrypt, which are 32 MiB of memory and three
// rounds now, so that they can grow later.
export function hashPassword(password: str): Result<String, IoError> {
    let salt: [u8; 16] = [0; 16];
    secureBytes(&mut salt)?;
    let key: [u8; 32] = [0; 32];
    scrypt(password.bytes(), &salt, 15, 8, 3, &mut key);
    return Ok(`$scrypt$ln=15,r=8,p=3$${unpadded(&salt)}$${unpadded(&key)}`);
}

// Whether a password belongs to a text from `hashPassword`. False when the
// text is something else.
export function checkPassword(password: str, stored: str): bool {
    const parts = stored.split("$").collect();
    if (parts.length != 5 || parts[0] != "" || parts[1] != "scrypt") { return false; }
    const settings = parts[2].split(",").collect();
    if (settings.length != 3) { return false; }
    let limits: [u32; 3] = [0; 3];
    for (const (i, name) of ["ln=", "r=", "p="].iterate().enumerate()) {
        const value = (settings[i].stripPrefix(*name) ?? "").parseU64() ?? 0;
        // A damaged text must not take all the memory.
        if (value == 0 || value > 20) { return false; }
        limits[i] = value as u32;
    }
    if (limits[1] << limits[0] > 1 << 23) { return false; }
    const (salt, wanted) = (decode(parts[3]), decode(parts[4]));
    if (salt == null || wanted == null || wanted!.length < 16 || wanted!.length > 64) { return false; }
    let key = Vector<u8>.new();
    key.resize(wanted!.length, 0);
    scrypt(password.bytes(), &salt!, limits[0], limits[1], limits[2], key.asMutSlice());
    return constantTimeEquals(&key, &wanted!);
}
