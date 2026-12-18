import { isSpace, isDigit, isIdentifierStart, isIdentifierContinue } from "std/ascii";
import { openRead, openWrite, readByte, writeByte } from "std/fs";

function doubleToken(first: i32, second: i32): i32 {
    if (second == 61) {
        if (first == 61) { return 128; }
        if (first == 33) { return 129; }
        if (first == 60) { return 130; }
        if (first == 62) { return 131; }
    }
    if (first == 38 && second == 38) { return 132; }
    if (first == 124 && second == 124) { return 133; }
    if ((first == second && (first == 43 || first == 45 || first == 60 || first == 62))
        || (first == 61 && second == 62)) { return 134; }
    return 0;
}

function isPunctuation(byte: i32): bool {
    return byte == 40 || byte == 41 || byte == 123 || byte == 125
        || byte == 91 || byte == 93 || byte == 58 || byte == 59
        || byte == 44 || byte == 46 || byte == 43 || byte == 45
        || byte == 42 || byte == 47 || byte == 37 || byte == 61
        || byte == 33 || byte == 60 || byte == 62 || byte == 38;
}

function main(): i32 {
    const input = openRead("source.dm");
    const output = openWrite("tokens.bin");
    let byte = readByte(input);
    while (byte != -1) {
        if (isSpace(byte)) {
            byte = readByte(input);
        } else if (isIdentifierStart(byte)) {
            byte = readByte(input);
            while (isIdentifierContinue(byte)) { byte = readByte(input); }
            writeByte(output, 1);
        } else if (isDigit(byte)) {
            byte = readByte(input);
            while (isDigit(byte)) { byte = readByte(input); }
            if (isIdentifierStart(byte)) { return 2; }
            writeByte(output, 2);
        } else if (byte == 34) {
            byte = readByte(input);
            while (byte != 34 && byte != 10 && byte != 13
                && byte != 92 && byte != 0 && byte != -1) {
                byte = readByte(input);
            }
            if (byte != 34) { return 2; }
            byte = readByte(input);
            writeByte(output, 3);
        } else {
            const first = byte;
            byte = readByte(input);
            if (first == 47 && byte == 47) {
                while (byte != 10 && byte != -1) { byte = readByte(input); }
            } else if (first == 47 && byte == 42) {
                byte = readByte(input);
                let closed = false;
                while (byte != -1 && !closed) {
                    if (byte == 42) {
                        byte = readByte(input);
                        if (byte == 47) {
                            closed = true;
                            byte = readByte(input);
                        }
                    } else {
                        byte = readByte(input);
                    }
                }
                if (!closed) { return 2; }
            } else {
                const pair = doubleToken(first, byte);
                if (pair != 0) {
                    writeByte(output, pair);
                    byte = readByte(input);
                } else if (isPunctuation(first)) {
                    writeByte(output, first);
                } else {
                    return 2;
                }
            }
        }
    }
    writeByte(output, 0);
    return 0;
}
