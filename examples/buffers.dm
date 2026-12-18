import { newBuffer, pushByte, byteAt, byteLength } from "std/bytes";

function at(buffer: &ByteBuffer, index: i32): i32 {
    return byteAt(buffer, index);
}

function main(): i32 {
    const source = newBuffer();
    let index = 0;
    while (index < 8192) {
        pushByte(source, index % 256);
        index = index + 1;
    }
    const moved = source;
    return byteLength(moved) / 8192 + at(&moved, 41);
}
