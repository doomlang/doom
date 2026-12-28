import { appendLiteral, byteAt, byteLength, newBuffer } from "std/bytes";
import { repeatByte } from "std/buffer";
import { printBytes } from "std/io";

function writeText(output: &mut ByteBuffer): bool {
    return appendLiteral(output, "DOOM café");
}

function main(): i32 {
    const output = newBuffer();
    if (!writeText(&mut output)) { return 1; }
    printBytes(output);
    if (!repeatByte(33, 1048576 - byteLength(output), &mut output)) { return 2; }
    if (!appendLiteral(output, "") || appendLiteral(output, "!")) { return 3; }
    if (byteLength(output) != 1048576 || byteAt(output, 1048575) != 33) { return 4; }
    return 0;
}
