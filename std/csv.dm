import { byteAt, byteLength, pushByte, truncateBytes } from "std/bytes";
import { appendRange } from "std/buffer";

export struct CsvField {
    status: i32;
    next: i32;
    endOfRow: bool;
}

function result(status: i32, next: i32, endOfRow: bool): CsvField {
    return CsvField { status: status, next: next, endOfRow: endOfRow };
}

// Accept a comma, LF, CRLF, or end of input after the current field.
function fieldEnd(input: &ByteBuffer, offset: i32, length: i32): CsvField {
    if (offset == length) { return result(0, offset, true); }
    const byte = byteAt(input, offset);
    if (byte == 44) { return result(0, offset + 1, false); }
    if (byte == 10) { return result(0, offset + 1, true); }
    if (byte == 13 && offset + 1 < length && byteAt(input, offset + 1) == 10) {
        return result(0, offset + 2, true);
    }
    return result(1, offset, false);
}

// Decode a field. Status 1 locates malformed input, and status 2 indicates
// insufficient output space. Either failure preserves the output buffer.
export function readCsvField(input: &ByteBuffer, offset: i32, output: &mut ByteBuffer): CsvField {
    const length = byteLength(input);
    if (offset < 0 || offset > length) { return result(1, offset, false); }
    let position = offset;
    if (position == length || byteAt(input, position) != 34) {
        while (position < length) {
            const byte = byteAt(input, position);
            if (byte == 34) { return result(1, position, false); }
            if (byte == 44 || byte == 10 || byte == 13) { break; }
            position = position + 1;
        }
        const field = fieldEnd(&input, position, length);
        if (field.status == 0 && !appendRange(&input, offset, position, &mut output)) {
            return result(2, offset, false);
        }
        return field;
    }

    const start = byteLength(output);
    position = position + 1;
    while (position < length) {
        const byte = byteAt(input, position);
        position = position + 1;
        if (byte == 34) {
            if (position == length || byteAt(input, position) != 34) {
                const field = fieldEnd(&input, position, length);
                if (field.status != 0) { truncateBytes(output, start); }
                return field;
            }
            position = position + 1;
        }
        if (byteLength(output) == 1048576) {
            truncateBytes(output, start);
            return result(2, offset, false);
        }
        pushByte(output, byte);
    }
    truncateBytes(output, start);
    return result(1, position, false);
}

// Append a field with quoting and doubled quote characters as required.
export function appendCsvField(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const length = byteLength(input);
    let quoted = false;
    let quotes = 0;
    let position = 0;
    while (position < length) {
        const byte = byteAt(input, position);
        if (byte == 34) { quotes = quotes + 1; }
        if (byte == 34 || byte == 44 || byte == 10 || byte == 13) { quoted = true; }
        position = position + 1;
    }
    if (!quoted) { return appendRange(&input, 0, length, &mut output); }
    if (length + quotes + 2 > 1048576 - byteLength(output)) { return false; }
    pushByte(output, 34);
    position = 0;
    while (position < length) {
        const byte = byteAt(input, position);
        if (byte == 34) { pushByte(output, 34); }
        pushByte(output, byte);
        position = position + 1;
    }
    pushByte(output, 34);
    return true;
}
