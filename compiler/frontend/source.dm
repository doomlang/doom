import { pushByte } from "std/bytes";
import { openRead, readByte } from "std/fs";

export function readSource(path: &ByteBuffer, output: &mut ByteBuffer): void {
    const input = openRead(path);
    let byte = readByte(input);
    while (byte != -1) {
        pushByte(output, byte);
        byte = readByte(input);
    }
}
