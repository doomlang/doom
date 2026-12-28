import { ConstantProgram } from "../semantic/constant.dm";
import { pushByte, pushI32LE } from "std/bytes";

export function span(output: &mut ByteBuffer, start: i32, end: i32): void {
    pushI32LE(output, 0);
    pushI32LE(output, start);
    pushI32LE(output, end);
}

export function bytecodeVersion(): i32 {
    return 23;
}

export function mainHeader(output: &mut ByteBuffer, registers: i32, instructions: i32): void {
    pushByte(output, 68);
    pushByte(output, 86);
    pushByte(output, 77);
    pushByte(output, 0);
    pushI32LE(output, bytecodeVersion());
    pushI32LE(output, 0); // Entry function index
    pushI32LE(output, 1); // Function count

    pushI32LE(output, 4);
    pushByte(output, 109);
    pushByte(output, 97);
    pushByte(output, 105);
    pushByte(output, 110);
    pushI32LE(output, 0); // Parameter count
    pushI32LE(output, 1); // One i32 result
    pushByte(output, 2);
    pushI32LE(output, registers);
    let count = 0;
    while (count < registers) {
        pushByte(output, 2); // i32 register
        count = count + 1;
    }
    pushI32LE(output, instructions);
}

export function encodeConstant(program: ConstantProgram, output: &mut ByteBuffer): void {
    mainHeader(&mut output, 1, 2);
    span(&mut output, program.expressionStart, program.expressionEnd);
    pushByte(output, 0);
    pushI32LE(output, 0);
    pushByte(output, 2);
    pushI32LE(output, program.value);

    span(&mut output, program.returnStart, program.returnEnd);
    pushByte(output, 8);
    pushI32LE(output, 0);
}
