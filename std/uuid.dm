// Universally unique identifiers, following RFC 9562.
import { decode, encode } from "./hex.dm";
import { IoError } from "./os.dm";
import { secureBytes } from "./random.dm";
import { unixNanoseconds } from "./time.dm";

export struct Uuid implements Clone, Display, Equal, Hashable, Ordered {
    bytes: [u8; 16];

    // Version 4: random.
    function random(): Result<Uuid, IoError> {
        let bytes: [u8; 16] = [0; 16];
        secureBytes(&mut bytes)?;
        return Ok(Uuid.marked(bytes, 4));
    }

    // Version 7: begins with the time, so later ones sort higher, which
    // suits the keys of databases.
    function timed(): Result<Uuid, IoError> {
        let bytes: [u8; 16] = [0; 16];
        secureBytes(&mut bytes)?;
        const milliseconds = unixNanoseconds() / 1000000;
        for (const i of 0..6) { bytes[i] = (milliseconds >> (40 - i * 8) & 255) as u8; }
        return Ok(Uuid.marked(bytes, 7));
    }

    private function marked(bytes: [u8; 16], version: u8): Uuid {
        let own = bytes;
        own[6] = own[6] & 0x0F | version << 4;
        own[8] = own[8] & 0x3F | 0x80;
        return Uuid { bytes: own };
    }

    // Read the form `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`.
    function parse(text: str): Uuid | null {
        if (text.length != 36) { return null; }
        let digits = String.new();
        for (const i of 0..36) {
            const isDash = i == 8 || i == 13 || i == 18 || i == 23;
            if (isDash != (text[i] == '-') || text[i] >= 128) { return null; }
            if (!isDash) { digits.pushChar(text[i] as u32); }
        }
        const decoded = decode(&digits);
        if (decoded == null) { return null; }
        let bytes: [u8; 16] = [0; 16];
        (&mut bytes).copyFrom(&decoded!);
        return Some(Uuid { bytes });
    }

    function version(self: &Uuid): u8 {
        return self.bytes[6] >> 4;
    }

    function format(self: &Uuid, out: &mut String): void {
        const digits = encode(&self.bytes);
        out.push(`${digits[..8]}-${digits[8..12]}-${digits[12..16]}-${digits[16..20]}-${digits[20..]}`);
    }

    function equals(self: &Uuid, other: &Uuid): bool {
        return self.bytes == other.bytes;
    }

    function compare(self: &Uuid, other: &Uuid): i32 {
        for (const i of 0..16) { if (self.bytes[i] != other.bytes[i]) { return self.bytes[i] < other.bytes[i] ? -1 : 1; } }
        return 0;
    }

    function hash(self: &Uuid, seed: u64): u64 {
        return self.bytes.hash(seed);
    }
}
