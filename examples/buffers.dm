import { newBuffer, pushByte, byteAt, byteLength } from "std/bytes";

function main(): i32 {
    const source = newBuffer();
    let index = 0;
    while (index < 8192) {
        pushByte(source, index % 256);
        index = index + 1;
    }
    const moved = source;
    return byteLength(moved) / 8192 + byteAt(moved, 41);
}
