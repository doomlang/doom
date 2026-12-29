import { appendLiteral, argBytes, byteLength, newBuffer, pushByte } from "std/bytes";
import { bytesEqual, appendRange } from "std/buffer";
import { appendI32, appendI64, parseI32, parseI64 } from "std/num";
import { trimAscii, appendUpperAscii, appendLowerAscii, equalAsciiFold, fieldRange, linePosition } from "std/text";

function main(): i32 {
    const minimumText = argBytes(0);
    const overflow = argBytes(1);
    const sentence = argBytes(2);
    const minimum = parseI64(&minimumText);
    if (!minimum.valid || minimum.value != -9223372036854775808) { return 1; }
    if (parseI64(&overflow).valid || parseI32(&minimumText).valid) { return 2; }
    const decimal = newBuffer();
    if (!appendI64(minimum.value, &mut decimal) || !bytesEqual(&minimumText, &decimal)) { return 3; }
    const small = newBuffer();
    if (!appendI32(-42, &mut small) || parseI32(&small).value != -42) { return 4; }
    const malformed = newBuffer();
    pushByte(malformed, 43);
    if (parseI64(&malformed).valid) { return 5; }

    const trimmed = newBuffer();
    const range = trimAscii(&sentence);
    if (!appendRange(&sentence, range.begin, range.end, &mut trimmed)) { return 6; }
    const word = fieldRange(&trimmed, 32, 0);
    if (word.begin != 0 || word.end != 4) { return 7; }
    const upper = newBuffer();
    const lower = newBuffer();
    if (!appendUpperAscii(&trimmed, &mut upper) || !appendLowerAscii(&upper, &mut lower)) { return 8; }
    if (!equalAsciiFold(&upper, &trimmed) || bytesEqual(&upper, &lower)) { return 9; }

    const lines = newBuffer();
    if (!appendLiteral(lines, "header")) { return 10; }
    pushByte(lines, 10);
    if (!appendLiteral(lines, "é")) { return 11; }
    pushByte(lines, 13);
    pushByte(lines, 10);
    if (!appendLiteral(lines, "last")) { return 12; }
    const narrow = linePosition(&lines, 7, 9);
    const end = linePosition(&lines, 7, byteLength(lines));
    if (!narrow.valid || narrow.line != 1 || narrow.column != 3) { return 13; }
    if (!end.valid || end.line != 2 || end.column != 5) { return 14; }
    if (linePosition(&lines, -1, 0).valid || linePosition(&lines, 7, 6).valid
        || linePosition(&lines, 7, byteLength(lines) + 1).valid) { return 15; }
    return 42;
}
