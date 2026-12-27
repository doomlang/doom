import { argBytes, argCount, byteAt, byteLength, newBuffer, pushByte } from "std/bytes";
import { printBytes, println } from "std/io";

function usage(): void {
    println("Usage: doom-cli echo TEXT");
    println("       doom-cli upper TEXT");
    println("       doom-cli --help");
}

function commandWord(argument: &ByteBuffer): i64 {
    // Pack short ASCII command names into a number for exact comparison.
    const length = byteLength(argument);
    if (length > 6) { return -1; }
    let word: i64 = 0;
    let index = 0;
    while (index < length) {
        const byte = byteAt(argument, index);
        if (byte == 0 || byte > 127) { return -1; }
        word = word * 128 + (byte as i64);
        index = index + 1;
    }
    return word;
}

function printUppercase(text: &ByteBuffer): void {
    const output = newBuffer();
    let index = 0;
    const length = byteLength(text);
    while (index < length) {
        let byte = byteAt(text, index);
        if (byte >= 97 && byte <= 122) { byte = byte - 32; } // ASCII a–z.
        pushByte(output, byte);
        index = index + 1;
    }
    printBytes(output);
}

function main(): i32 {
    const count = argCount();
    if (count == 0) {
        usage();
        return 0;
    }

    const command = argBytes(0);
    const word = commandWord(&command);
    if (count == 1 && (word == 219772528 || word == 1558487594608)) { // help or --help
        usage();
        return 0;
    }
    const echo = word == 213447791; // echo
    const upper = word == 31643677426; // upper
    if (count != 2 || !(echo || upper)) {
        usage();
        return 2;
    }

    const text = argBytes(1);
    if (echo) {
        printBytes(text);
    } else {
        printUppercase(&text);
    }
    println("");
    return 0;
}
