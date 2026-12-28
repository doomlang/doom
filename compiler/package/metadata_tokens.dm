import { byteAt, byteLength } from "std/bytes";
import { isDigit } from "std/ascii";

export struct MetadataToken {
    kind: i32;
    start: i32;
    end: i32;
}

function token(kind: i32, start: i32, end: i32): MetadataToken {
    return MetadataToken { kind: kind, start: start, end: end };
}

function bare(byte: i32): bool {
    return isDigit(byte) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 45 || byte == 95;
}

// Kind 1 is a bare token, 2 a quoted string, 10 a newline, and 0 EOF.
export function metadataToken(bytes: &ByteBuffer, start: i32): MetadataToken {
    const length = byteLength(bytes);
    let pos = start;
    while (pos < length) {
        const c = byteAt(bytes, pos);
        if (c == 35) {
            while (pos < length && byteAt(bytes, pos) != 10 && byteAt(bytes, pos) != 13) {
                const b = byteAt(bytes, pos);
                if ((b < 32 && b != 9) || b == 127) { return token(-1, pos, pos); }
                pos = pos + 1;
            }
        } else if (c == 32 || c == 9) {
            pos = pos + 1;
        } else { break; }
    }
    if (pos == length) { return token(0, pos, pos); }
    const first = pos;
    const c = byteAt(bytes, pos);
    pos = pos + 1;
    if (bare(c)) {
        while (pos < length && bare(byteAt(bytes, pos))) { pos = pos + 1; }
        return token(1, first, pos);
    }
    if (c == 34 || c == 39) {
        while (pos < length) {
            const b = byteAt(bytes, pos);
            if (b == c) { return token(2, first, pos + 1); }
            if ((b < 32 && b != 9) || b == 127) { return token(-1, pos, pos); }
            if (c == 34 && b == 92) {
                pos = pos + 1;
                if (pos == length || byteAt(bytes, pos) == 10 || byteAt(bytes, pos) == 13) {
                    return token(-1, pos, pos);
                }
            }
            pos = pos + 1;
        }
        return token(-1, pos, pos);
    }
    if (c == 13 && pos < length && byteAt(bytes, pos) == 10) { return token(10, first, pos + 1); }
    if (c == 10 || c == 44 || c == 46 || c == 61 || c == 91 || c == 93 || c == 123 || c == 125) {
        return token(c, first, pos);
    }
    return token(-1, first, pos);
}

export function bareKey(bytes: &ByteBuffer, key: MetadataToken): MetadataToken {
    if (key.kind == 2) { return token(1, key.start + 1, key.end - 1); }
    return key;
}

export function keyCode(bytes: &ByteBuffer, key: MetadataToken): i32 {
    const name = bareKey(&bytes, key);
    if (name.kind != 1) { return 0; }
    let left: i64 = 0;
    let right: i64 = 0;
    let pos = name.start;
    const length = name.end - pos;
    if (length > 15) { return 0; }
    while (pos < name.end) {
        const byte = byteAt(bytes, pos) as i64;
        if (byte > 127) { return 0; }
        if (pos - name.start < 8) { left = left * 128 + byte; }
        else { right = right * 128 + byte; }
        pos = pos + 1;
    }
    if (length == 7 && left == 495940904973285 && right == 0) { return 1; } // package
    if (length == 12 && left == 56743073674769134 && right == 209351411) { return 2; } // dependencies
    if (length == 4 && left == 232290021 && right == 0) { return 3; } // name
    if (length == 5 && left == 27344583033 && right == 0) { return 4; } // entry
    if (length == 7 && left == 522470666434542 && right == 0) { return 5; } // version
    if (length == 4 && left == 236485224 && right == 0) { return 6; } // path
    if (length == 8 && left == 66876245303621491 && right == 0) { return 7; } // versions
    if (length == 8 && left == 64624064869513593 && right == 0) { return 8; } // registry
    if (length == 15 && left == 61791963407022580 && right == 421793910004406) { return 9; } // manifest_sha256
    if (length == 14 && left == 64624235556696799 && right == 3979491449526) { return 10; } // release_sha256
    return 0;
}
