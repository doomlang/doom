import { pushI32LE } from "std/bytes";

export function appendNode(output: &mut ByteBuffer, kind: i32, start: i32, end: i32, children: i32): void {
    pushI32LE(output, kind);
    pushI32LE(output, start);
    pushI32LE(output, end);
    pushI32LE(output, children);
}
