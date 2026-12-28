import { argBytes, argCount, byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { repeatByte } from "std/buffer";
import { printBytes } from "std/io";
import { appendJsonString, readJsonString } from "std/json";

function main(): i32 {
    const input = argBytes(0);
    const output = newBuffer();
    const length = byteLength(input);
    if (argCount() == 1) {
        if (!appendJsonString(&input, 0, length, &mut output)) { return 1; }
        printBytes(output);
        return 0;
    }
    const mode = argBytes(1);
    if (byteAt(mode, 0) == 100) {
        pushByte(output, 33);
        const decoded = readJsonString(&input, 0, length, &mut output);
        printBytes(output);
        if (decoded.status != 0) { return decoded.status; }
        if (decoded.next < length && byteAt(input, decoded.next) != 44) { return 3; }
        return 0;
    }
    if (byteAt(mode, 0) == 114) {
        pushByte(output, 255);
        const destination = newBuffer();
        pushByte(destination, 33);
        if (appendJsonString(&output, 0, 1, &mut destination)) { return 4; }
        if (appendJsonString(&input, 0, 1, &mut destination)) { return 5; }
        if (appendJsonString(&input, -1, length, &mut destination)) { return 6; }
        if (appendJsonString(&input, 0, length + 1, &mut destination)) { return 7; }
        printBytes(destination);
        return 0;
    }
    if (!repeatByte(33, 1048575, &mut output)) { return 8; }
    if (appendJsonString(&input, 0, 0, &mut output)) { return 9; }
    const decoded = readJsonString(&input, 0, length, &mut output);
    if (decoded.status != 2 || byteLength(output) != 1048575) { return 10; }
    if (byteAt(output, 1048574) != 33) { return 11; }
    return 0;
}
