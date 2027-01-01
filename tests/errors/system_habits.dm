// What people who know C, Rust, and TypeScript try in programs close to the machine.
import { walkDirectory } from "std/fs";

enum Flag { Packed = 1, Signed = 4 }

struct Node { value: i32; next: *mut Node | null; }

function sum(head: *mut Node | null): i32 {
    let total = 0;
    let at = head;
    while (at != null) {
        unsafe {
            total += at.value; //! has no field 'value', check it for null first, or use '!'
            at = at!.next;
        }
    }
    return total;
}

unsafe function skip(start: *const u8, count: usize): *const u8 {
    return start + count; //! does not accept *const u8, 'start[n]' is the value 'n' places behind it, and 'pointerAdd' of std/memory moves it
}

function main(): void {
    const number: u32 = 0xD00D;
    println(number.toLittleEndianBytes()); //! has no method 'toLittleEndianBytes', 'ByteWriter' of std/binary writes the bytes of numbers
    println(u32.from_le_bytes([1, 2, 3, 4])); //! 'ByteReader' of std/binary reads numbers from bytes
    println(Flag.Packed | Flag.Signed); //! operator '|' does not accept Flag, flags are 'const' numbers
    for (const _ of walkDirectory(".")?) {} //! found Walk, it cannot fail, remove the '?'
    println(hex([1 as u8])); //! unknown name 'hex', use 'encode' of std/hex
    const numbers: Vector<u32> = Vector.new();
    for (const item of [1, 2]) { numbers.contains(item); } //! 'contains' does not work with T = u32, Q = i32: cannot compare u32 with i32
}
