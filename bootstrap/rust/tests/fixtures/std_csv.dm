import { argBytes, byteLength, newBuffer, truncateBytes } from "std/bytes";
import { bytesEqual } from "std/buffer";
import { appendCsvField, readCsvField } from "std/csv";

function main(): i32 {
    const input = argBytes(0);
    const raw = argBytes(1);
    const quoted = argBytes(2);
    const last = argBytes(3);
    const invalid = argBytes(4);
    const output = newBuffer();
    const encoded = newBuffer();

    const first = readCsvField(&input, 0, &mut output);
    if (first.status != 0 || first.endOfRow || !bytesEqual(&output, &raw)) { return 1; }
    if (!appendCsvField(&output, &mut encoded) || !bytesEqual(&encoded, &quoted)) { return 2; }
    truncateBytes(output, 0);
    const second = readCsvField(&input, first.next, &mut output);
    if (second.status != 0 || !second.endOfRow || !bytesEqual(&output, &last)) { return 3; }
    const rejected = readCsvField(&invalid, 0, &mut output);
    if (rejected.status != 1 || !bytesEqual(&output, &last)) { return 4; }
    truncateBytes(output, 0);
    const third = readCsvField(&input, second.next, &mut output);
    const fourth = readCsvField(&input, third.next, &mut output);
    if (third.status != 0 || third.endOfRow || fourth.status != 0 || !fourth.endOfRow ||
        fourth.next != byteLength(input) || byteLength(output) != 0) { return 5; }
    return 42;
}
