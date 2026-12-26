import { byteLength, pushByte } from "std/bytes";
import { openRead, readByte } from "std/fs";

export function readSource(path: &ByteBuffer, output: &mut ByteBuffer): bool {
    const input = openRead(path);
    let length = byteLength(output);
    let byte = readByte(input);
    while (byte != -1) {
        if (length >= 1048576) { return false; }
        pushByte(output, byte);
        length = length + 1;
        byte = readByte(input);
    }
    return true;
}
