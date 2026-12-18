import { isSpace, isDigit, isIdentifierStart, isIdentifierContinue } from "std/ascii";
import { openRead, openWrite, readByte, writeByte } from "std/fs";

import { doubleToken, isPunctuation } from "./punctuation.dm";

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
