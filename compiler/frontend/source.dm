import { byteLength } from "std/bytes";
import { tryReadFile } from "std/fs";

export function readSource(path: &ByteBuffer, output: &mut ByteBuffer): i32 {
    return tryReadFile(path, 1048576 - byteLength(output), output);
}
