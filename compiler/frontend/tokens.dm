import { isSpace, isDigit, isIdentifierStart, isIdentifierContinue } from "std/ascii";
import { byteAt, byteLength } from "std/bytes";
import { doubleToken, isPunctuation } from "./punctuation.dm";

export struct Token {
    kind: i32;
    start: i32;
    end: i32;
}

function sourceByte(source: &ByteBuffer, position: i32): i32 {
    if (position >= byteLength(source)) { return -1; }
    return byteAt(source, position);
}

function token(kind: i32, start: i32, end: i32): Token {
    return Token { kind: kind, start: start, end: end };
}

function wordKind(word: i64, size: i32): i32 {
    // At most eight ASCII bytes are packed in base 128, without hashing.
    if (size > 8) { return 1; }
    if (word == 57939273082107886) { return 201; } // function
    if (word == 3944367356270) { return 202; } // return
    if (word == 1782516) { return 203; } // let
    if (word == 26809711092) { return 204; } // const
    if (word == 13542) { return 205; } // if
    if (word == 213596645) { return 206; } // else
    if (word == 32163657317) { return 207; } // while
    if (word == 12531) { return 208; } // as
    if (word == 245152485) { return 209; } // true
    if (word == 27585624549) { return 210; } // false
    if (word == 3637268707700) { return 211; } // import
    if (word == 3502782544244) { return 212; } // export
    if (word == 3502790769006) { return 213; } // extern
    if (word == 4049860064101) { return 214; } // unsafe
    if (word == 215791597) { return 215; } // from
    if (word == 3982749430260) { return 216; } // struct
    if (word == 213629677) { return 254; } // enum
    if (word == 448357218366067) { return 254; } // extends
    if (word == 1685490) { return 254; } // for
    if (word == 14310) { return 254; } // of
    if (word == 26547417323) { return 254; } // break
    if (word == 56224039483194085) { return 254; } // continue
    if (word == 29464801768) { return 254; } // match
    if (word == 232617580) { return 254; } // null
    if (word == 56224004072699621) { return 254; } // comptime
    return 1;
}

// 0 is EOF, 1 is an identifier, 2 is a decimal literal, 3 is a quoted literal.
// ASCII single-character punctuation keeps its byte value. Compound operators
// use the shared punctuation table. 254 is reserved and 255 is malformed input.
export function nextToken(source: &ByteBuffer, offset: i32): Token {
    let position = offset;
    let skipping = true;
    while (skipping) {
        const first = sourceByte(&source, position);
        const second = sourceByte(&source, position + 1);
        if (isSpace(first)) {
            position = position + 1;
        } else if (first == 47 && second == 47) {
            position = position + 2;
            let byte = sourceByte(&source, position);
            while (byte != -1 && byte != 10) {
                position = position + 1;
                byte = sourceByte(&source, position);
            }
        } else if (first == 47 && second == 42) {
            const start = position;
            position = position + 2;
            let closed = false;
            while (sourceByte(&source, position) != -1 && !closed) {
                if (sourceByte(&source, position) == 42 && sourceByte(&source, position + 1) == 47) {
                    closed = true;
                    position = position + 2;
                } else {
                    position = position + 1;
                }
            }
            if (!closed) { return token(255, start, position); }
        } else {
            skipping = false;
        }
    }

    const start = position;
    const first = sourceByte(&source, position);
    if (first == -1) { return token(0, start, start); }
    if (isIdentifierStart(first)) {
        let word: i64 = 0;
        let size = 0;
        let byte = first;
        while (isIdentifierContinue(byte)) {
            if (size < 8) { word = word * 128 + (byte as i64); }
            size = size + 1;
            position = position + 1;
            byte = sourceByte(&source, position);
        }
        // The two longer reserved spellings use a checked suffix.
        if (size == 9 && word == 59597543307849955 && sourceByte(&source, start + 8) == 101) {
            return token(254, start, position);
        }
        if (size == 10 && word == 59593009674285806 && sourceByte(&source, start + 8) == 116
            && sourceByte(&source, start + 9) == 115) {
            return token(254, start, position);
        }
        return token(wordKind(word, size), start, position);
    }
    if (isDigit(first)) {
        // Accumulate in two decimal limbs to check the full unsigned 64-bit range.
        let high: i64 = 0;
        let low: i64 = 0;
        let byte = first;
        while (isDigit(byte)) {
            const next = low * 10 + ((byte - 48) as i64);
            high = high * 10 + next / 1000000000;
            low = next % 1000000000;
            position = position + 1;
            if (high > 18446744073 || (high == 18446744073 && low > 709551615)) {
                return token(255, start, position);
            }
            byte = sourceByte(&source, position);
        }
        if (isIdentifierStart(byte)) { return token(255, start, position + 1); }
        return token(2, start, position);
    }
    if (first == 34) {
        position = position + 1;
        let byte = sourceByte(&source, position);
        while (byte != 34 && byte != 10 && byte != 13 && byte != 92 && byte != 0 && byte != -1) {
            position = position + 1;
            byte = sourceByte(&source, position);
        }
        if (byte != 34) { return token(255, start, position); }
        return token(3, start, position + 1);
    }
    const pair = doubleToken(first, sourceByte(&source, position + 1));
    if (pair != 0) { return token(pair, start, position + 2); }
    if (isPunctuation(first)) { return token(first, start, position + 1); }
    return token(255, start, position + 1);
}

export function invalidUtf8(source: &ByteBuffer): i32 {
    let position = 0;
    const size = byteLength(source);
    while (position < size) {
        const first = byteAt(source, position);
        let width = 1;
        if (first >= 128) {
            let lower = 128;
            let upper = 191;
            if (first >= 194 && first <= 223) {
                width = 2;
            } else if (first >= 224 && first <= 239) {
                width = 3;
                if (first == 224) { lower = 160; }
                if (first == 237) { upper = 159; }
            } else if (first >= 240 && first <= 244) {
                width = 4;
                if (first == 240) { lower = 144; }
                if (first == 244) { upper = 143; }
            } else {
                return position;
            }
            const second = sourceByte(&source, position + 1);
            if (second < lower || second > upper) { return position; }
            let index = 2;
            while (index < width) {
                const byte = sourceByte(&source, position + index);
                if (byte < 128 || byte > 191) { return position; }
                index = index + 1;
            }
        }
        position = position + width;
    }
    return -1;
}
