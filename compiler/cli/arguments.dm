import { argBytes, byteAt, byteLength } from "std/bytes";
import { StdLocation } from "../frontend/modules.dm";

function packed(arg: &ByteBuffer, start: i32, end: i32): i64 {
    let value: i64 = 0;
    let offset = start;
    while (offset < end) {
        const byte = byteAt(arg, offset);
        if (byte > 127) { return -1; }
        value = value * 128 + (byte as i64);
        offset = offset + 1;
    }
    return value;
}

export function named(index: i32, length: i32, prefix: i64, suffix: i64): bool {
    const arg = argBytes(index);
    if (byteLength(arg) != length) { return false; }
    let split = length;
    if (split > 8) { split = 8; }
    return packed(&arg, 0, split) == prefix && packed(&arg, split, length) == suffix;
}

export function stdOption(next: i32, count: i32): StdLocation {
    if (count == next) { return StdLocation { argument: -1, directory: false }; }
    if (count == next + 2) {
        if (named(next, 9, 25534642715849321, 114)) { // --std-dir
            return StdLocation { argument: next + 1, directory: true };
        }
        if (named(next, 11, 25534642715848947, 1635561)) { // --std-ascii
            return StdLocation { argument: next + 1, directory: false };
        }
    }
    return StdLocation { argument: -2, directory: false };
}

export function helpFlag(index: i32): bool {
    return named(index, 6, 1558487594608, 0) || named(index, 2, 5864, 0); // --help or -h
}
