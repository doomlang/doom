import { argBytes, pushByte } from "std/bytes";
import { openRead, openWrite, readByte, writeByte } from "std/fs";

function main(): i32 {
    const sourcePath = argBytes(0);
    const targetPath = argBytes(1);
    pushByte(targetPath, 46);
    pushByte(targetPath, 111);
    const source = openRead(sourcePath);
    const target = openWrite(targetPath);
    let byte = readByte(source);
    while (byte != -1) {
        writeByte(target, byte);
        byte = readByte(source);
    }
    return 0;
}
