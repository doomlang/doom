import { byteAt, byteLength } from "std/bytes";
import { isDigit } from "std/ascii";

function identifierByte(byte: i32): bool {
    return isDigit(byte) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 45;
}

function numberEnd(bytes: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (pos < end && isDigit(byteAt(bytes, pos))) {
        pos = pos + 1;
    }
    const length = pos - start;
    if (length == 0 || (length > 1 && byteAt(bytes, start) == 48) || length > 20) { return -1; }
    if (length == 20) {
        const digits = [49, 56, 52, 52, 54, 55, 52, 52, 48, 55, 51, 55, 48, 57, 53, 53, 49, 54, 49, 53];
        let i = 0;
        while (i < 20) {
            const byte = byteAt(bytes, start + i);
            if (byte > digits[i]) { return -1; }
            if (byte < digits[i]) { return pos; }
            i = i + 1;
        }
    }
    return pos;
}

function suffixEnd(bytes: &ByteBuffer, start: i32, end: i32, prerelease: bool): i32 {
    let pos = start;
    while (true) {
        const begin = pos;
        let numeric = true;
        while (pos < end && identifierByte(byteAt(bytes, pos))) {
            if (!isDigit(byteAt(bytes, pos))) { numeric = false; }
            pos = pos + 1;
        }
        if (pos == begin || (prerelease && numeric && pos - begin > 1 && byteAt(bytes, begin) == 48)) { return -1; }
        if (pos == end || byteAt(bytes, pos) != 46) { return pos; }
        pos = pos + 1;
    }
    return -1;
}

// Validate an exact SemVer version in a half-open byte range.
export function validVersion(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    if (begin < 0 || end <= begin || end > byteLength(bytes)) { return false; }
    let pos = numberEnd(&bytes, begin, end);
    let part = 0;
    while (part < 2) {
        if (pos < 0 || pos == end || byteAt(bytes, pos) != 46) { return false; }
        pos = numberEnd(&bytes, pos + 1, end);
        part = part + 1;
    }
    if (pos >= 0 && pos < end && byteAt(bytes, pos) == 45) {
        pos = suffixEnd(&bytes, pos + 1, end, true);
    }
    if (pos >= 0 && pos < end && byteAt(bytes, pos) == 43) {
        pos = suffixEnd(&bytes, pos + 1, end, false);
    }
    return pos == end;
}
