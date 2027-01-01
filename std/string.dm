// Owned text.
import { panic, pointerAdd, pointerWrite, strFrom } from "./core/intrinsics.dm";
import { moveElements, reallocate, release } from "./memory.dm";
import { Display, Equal, Hashable, Ordered } from "./core/interfaces.dm";
import { appendFixed } from "./core/numbers.dm";
import { invalidUtf8Offset, isUtf8 } from "./core/text.dm";

// Owned, growable UTF-8 text. Every `str` method is available on a String.
export struct String implements Clone {
    private data: *mut u8;
    readonly length: usize;
    readonly capacity: usize;

    function new(): String {
        return String { data: 1 as *mut u8, length: 0, capacity: 0 };
    }

    function withCapacity(capacity: usize): String {
        let text = String.new();
        text.reserve(capacity);
        return text;
    }

    function from(text: str): String {
        let copy = String.withCapacity(text.length);
        copy.push(text);
        return copy;
    }

    // Copy bytes that contain valid UTF-8.
    function fromUtf8(bytes: []u8): String | null {
        if (!isUtf8(bytes)) { return null; }
        return String.from(unsafe { strFrom(bytes.pointer, bytes.length) });
    }

    // Copy bytes and put a replacement character where they are not UTF-8.
    function fromUtf8Lossy(bytes: []u8): String {
        let out = String.withCapacity(bytes.length);
        let start: usize = 0;
        while (start < bytes.length) {
            const bad = invalidUtf8Offset(&bytes[start..]);
            const end = bad == null ? bytes.length : start + bad!;
            out.push(unsafe { strFrom(pointerAdd(bytes.pointer as *mut u8, start), end - start) });
            if (bad == null) { break; }
            out.push("\u{FFFD}");
            start = end + 1;
        }
        return out;
    }

    function asStr(self: &String): str {
        return unsafe { strFrom(self.data, self.length) };
    }

    function reserve(self: &mut String, additional: usize): void {
        const needed = self.length + additional;
        if (needed <= self.capacity) { return; }
        let capacity = self.capacity * 2;
        if (capacity < needed) { capacity = needed; }
        if (capacity < 16) { capacity = 16; }
        unsafe { self.data = reallocate(self.data, self.capacity, capacity); }
        self.capacity = capacity;
    }

    function push(self: &mut String, text: str): void {
        self.reserve(text.length);
        unsafe { moveElements(pointerAdd(self.data, self.length), text.pointer, text.length); }
        self.length += text.length;
    }

    // Append a copy of the first bytes, which must be whole characters.
    @caller
    function pushOwn(self: &mut String, count: usize): void {
        if (count > self.length || self.asStr()[..count].length != count) { panic("text ends too early"); }
        self.reserve(count);
        unsafe { moveElements(pointerAdd(self.data, self.length), self.data, count); }
        self.length += count;
    }

    // Append one ASCII character.
    function pushAscii(self: &mut String, byte: u8): void {
        if (byte > 127) { panic("byte is not an ASCII character"); }
        if (self.length == self.capacity) { self.reserve(1); }
        unsafe { pointerWrite(pointerAdd(self.data, self.length), byte); }
        self.length += 1;
    }

    // Append a Unicode scalar value.
    function pushChar(self: &mut String, scalar: u32): void {
        if (scalar < 0x80) {
            self.pushAscii(scalar as u8);
            return;
        }
        if (scalar > 0x10FFFF || scalar >= 0xD800 && scalar < 0xE000) { panic("invalid Unicode scalar value"); }
        self.reserve(4);
        let bytes: [u8; 4] = [0; 4];
        let count: usize = 2;
        if (scalar < 0x800) {
            bytes[0] = (0xC0 | (scalar >> 6)) as u8;
        } else if (scalar < 0x10000) {
            bytes[0] = (0xE0 | (scalar >> 12)) as u8;
            bytes[1] = (0x80 | ((scalar >> 6) & 63)) as u8;
            count = 3;
        } else {
            bytes[0] = (0xF0 | (scalar >> 18)) as u8;
            bytes[1] = (0x80 | ((scalar >> 12) & 63)) as u8;
            bytes[2] = (0x80 | ((scalar >> 6) & 63)) as u8;
            count = 4;
        }
        bytes[count - 1] = (0x80 | (scalar & 63)) as u8;
        for (const i of 0..count) {
            unsafe { pointerWrite(pointerAdd(self.data, self.length), bytes[i]); }
            self.length += 1;
        }
    }

    // Remove the last character and return it, or null when there is none.
    function pop(self: &mut String): u32 | null {
        let start = self.length;
        while (start > 0) {
            start -= 1;
            if ((self.asStr().bytes()[start] & 0xC0) != 0x80) { break; }
        }
        const last = self.asStr()[start..].chars().next();
        self.length = start;
        return last;
    }

    // Append a number with a fixed number of decimal places.
    function pushFixed(self: &mut String, value: f64, places: u32): void {
        appendFixed(value, places, self);
    }

    // Fill the text since an offset up to a width in characters. Templates call
    // this for `${value:>8}`. The style is 1 for text on the left, 2 on the right,
    // or 3 in the center, and 4 more for zeros instead of spaces.
    function fillWidth(self: &mut String, start: usize, width: usize, style: u32): void {
        const count = self.asStr()[start..].chars().count();
        if (count >= width) { return; }
        const missing = width - count;
        const fill: u8 = style >= 4 ? '0' : ' ';
        for (const _ of 0..missing) { self.pushAscii(fill); }
        const before = match (style & 3) { 2 => missing, 3 => missing / 2, _ => 0 };
        if (before == 0) { return; }
        // Zeros stand between the sign and the digits.
        const first = self.asStr().bytes()[start];
        const isSigned = style >= 4 && (first == '-' || first == '+');
        const from = isSigned ? start + 1 : start;
        unsafe {
            const place = pointerAdd(self.data, from);
            moveElements(pointerAdd(place, before), place, self.length - missing - from);
            for (const i of 0..before) { pointerWrite(pointerAdd(place, i), fill); }
        }
    }

    // Insert text at a position, which must be a character boundary.
    @caller
    function insert(self: &mut String, at: usize, text: str): void {
        const rest = String.from(self.asStr()[at..]);
        self.length = at;
        self.push(text);
        self.push(&rest);
    }

    // Remove a range, which must begin and end on character boundaries.
    @caller
    function removeRange(self: &mut String, start: usize, end: usize): void {
        const rest = String.from(self.asStr()[start..][end - start..]);
        self.length = start;
        self.push(&rest);
    }

    // Keep the first `length` bytes, which must end on a character boundary.
    function truncate(self: &mut String, length: usize): void {
        if (length < self.length) {
            const kept = self.asStr()[0..length].length;
            self.length = kept;
        }
    }

    function clear(self: &mut String): void {
        self.length = 0;
    }

    function clone(self: &String): String {
        return String.from(self.asStr());
    }

    function drop(self: &mut String): void {
        unsafe { release(self.data, self.capacity); }
        self.capacity = 0;
    }
}

extend String implements Display, Equal, Ordered, Hashable {
    function format(self: &String, out: &mut String): void {
        out.push(self.asStr());
    }

    function equals(self: &String, other: &String): bool {
        return self.asStr() == other.asStr();
    }

    function compare(self: &String, other: &String): i32 {
        return self.asStr().compare(&other.asStr());
    }

    function hash(self: &String, seed: u64): u64 {
        return self.asStr().hash(seed);
    }
}

unsafe extend String implements ThreadSafe {}
