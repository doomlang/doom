import { argBytes, argCount, byteLength, newBuffer, pushByte } from "std/bytes";
import { repeatByte } from "std/buffer";
import { jsonNodeAt, parseJson } from "std/json";
import { printBytes } from "std/io";
import { appendI32 } from "std/num";

function main(): i32 {
    const input = argBytes(0);
    const tree = newBuffer();
    let prefix = 16;
    if (argCount() > 1) { prefix = 1048560; }
    if (!repeatByte(77, prefix, &mut tree)) { return 99; }
    const parsed = parseJson(&input, 0, byteLength(input), &mut tree);
    if (parsed.status != 0 && byteLength(tree) != prefix) { return 98; }
    const report = newBuffer();
    if (parsed.status != 0) {
        appendI32(parsed.next, &mut report);
        printBytes(report);
        return parsed.status;
    }
    let index = 1;
    while (index < byteLength(tree) / 16) {
        const node = jsonNodeAt(&tree, index);
        appendI32(node.kind, &mut report);
        pushByte(report, 32);
        appendI32(node.start, &mut report);
        pushByte(report, 32);
        appendI32(node.end, &mut report);
        pushByte(report, 32);
        appendI32(node.next, &mut report);
        pushByte(report, 10);
        index = index + 1;
    }
    printBytes(report);
    return 0;
}
