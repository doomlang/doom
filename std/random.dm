// Random numbers. `Random` is fast and predictable. Use `secureBytes` for
// keys and tokens.
import { IoError, checkStatus } from "./os.dm";
import { mixHash } from "./core/numbers.dm";
import { truncate, wrappingAdd, wrappingMul, wrappingSub } from "./core/intrinsics.dm";

extern "C" {
    function doom_rt_random(to: *mut u8, count: usize): i64;
}

// Fill a slice from the operating system.
export function secureBytes(out: []mut u8): Result<void, IoError> {
    checkStatus(unsafe { doom_rt_random(out.pointer, out.length) })?;
    return Ok();
}

// The xoshiro256** generator. Equal seeds give equal sequences.
export struct Random {
    private state: [u64; 4];

    function seeded(seed: u64): Random {
        let state: [u64; 4] = [0; 4];
        let value = seed;
        for (const i of 0..4) {
            value = wrappingAdd(value, 0x9E3779B97F4A7C15);
            state[i] = mixHash(value);
        }
        return Random { state: state };
    }

    // Seed from the operating system.
    function new(): Random {
        let bytes: [u8; 8] = [0; 8];
        secureBytes(&mut bytes).expect("no source of random numbers");
        let seed: u64 = 0;
        for (const byte of bytes) { seed = (seed << 8) | byte as u64; }
        return Random.seeded(seed);
    }

    function next(self: &mut Random): u64 {
        const s = &mut self.state;
        const result = wrappingMul(wrappingMul(s[1], 5).rotateLeft(7), 9);
        const shifted = s[1] << 17;
        s[2] ^= s[0];
        s[3] ^= s[1];
        s[1] ^= s[2];
        s[0] ^= s[3];
        s[2] ^= shifted;
        s[3] = s[3].rotateLeft(45);
        return result;
    }

    // An unbiased number below a limit.
    @caller
    function below(self: &mut Random, limit: u64): u64 {
        assert(limit > 0, "the limit must be positive");
        const excess = (wrappingAdd(~limit, 1)) % limit;
        while (true) {
            const value = self.next();
            if (value >= excess) { return value % limit; }
        }
        return 0;
    }

    // From `low` up to, but not including, `high`.
    @caller
    function range(self: &mut Random, low: i64, high: i64): i64 {
        assert(low < high, "the range is empty");
        // The distance can be larger than the largest `i64`.
        const size = truncate<u64, i64>(wrappingSub(high, low));
        return wrappingAdd(low, truncate<i64, u64>(self.below(size)));
    }

    // From 0 up to, but not including, 1.
    function float(self: &mut Random): f64 {
        return (self.next() >> 11) as f64 / 9007199254740992.0;
    }

    function chance(self: &mut Random, probability: f64): bool {
        return self.float() < probability;
    }

    function shuffle<T>(self: &mut Random, items: []mut T): void {
        let i = items.length;
        while (i > 1) {
            i -= 1;
            items.swap(i, self.below(i as u64 + 1) as usize);
        }
    }

    function choose<T>(self: &mut Random, items: []T): (&T) | null {
        if (items.length == 0) { return null; }
        return &items[self.below(items.length as u64) as usize];
    }
}
