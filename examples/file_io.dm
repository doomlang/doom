import { openRead, openWrite, readByte, writeByte } from "std/fs";

function copyByte(): i32 {
    const input = openRead("input.bin");
    const reader = input;
    const byte = readByte(reader);
    if (byte == -1) {
        return 2;
    }
    const output = openWrite("output.bin");
    writeByte(output, byte);
    return 0;
}

function main(): i32 {
    return copyByte();
}
