import { argBytes, argCount, byteLength, newBuffer, truncateBytes } from "std/bytes";
import { printBytes, println } from "std/io";
import { appendRange } from "std/buffer";
import { readBounded } from "std/files";
import { appendI64, parseI64 } from "std/num";
import { fieldRange, trimAscii } from "std/text";

function main(): i32 {
    if (argCount() != 1) {
        println("Usage: sum-file INPUT");
        return 2;
    }
    const path = argBytes(0);
    const input = newBuffer();
    if (!readBounded(&path, 65536, &mut input)) {
        println("sum-file: input exceeds 64 KiB");
        return 2;
    }

    const line = newBuffer();
    const number = newBuffer();
    let sum: i64 = 0;
    let offset = 0;
    while (offset < byteLength(input)) {
        const field = fieldRange(&input, 10, offset);
        truncateBytes(line, 0);
        appendRange(&input, field.begin, field.end, &mut line);
        const trimmed = trimAscii(&line);
        if (trimmed.begin != trimmed.end) {
            truncateBytes(number, 0);
            appendRange(&line, trimmed.begin, trimmed.end, &mut number);
            const parsed = parseI64(&number);
            if (!parsed.valid) {
                println("sum-file: expected one signed decimal integer per line");
                return 2;
            }
            const value = parsed.value;
            if ((value > 0 && sum > 9223372036854775807 - value)
                || (value < 0 && sum < -9223372036854775808 - value)) {
                println("sum-file: sum exceeds the i64 range");
                return 2;
            }
            sum = sum + value;
        }
        offset = field.end + 1;
    }

    const output = newBuffer();
    appendI64(sum, &mut output);
    printBytes(output);
    println("");
    return 0;
}
