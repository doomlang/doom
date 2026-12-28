import { byteLength, newBuffer, truncateBytes } from "std/bytes";
import { tryOpenRead, streamStatus, tryReadChunk } from "std/fs";

export function readSource(path: &ByteBuffer, output: &mut ByteBuffer): i32 {
    const file = tryOpenRead(path);
    const status = streamStatus(file);
    if (status != 0) { return status; }

    const start = byteLength(output);
    let remaining = 1048576 - start;
    while (remaining > 0) {
        let limit = 8192;
        if (remaining < limit) { limit = remaining; }
        const count = tryReadChunk(file, limit, output);
        if (count < 0) {
            truncateBytes(output, start);
            return -count;
        }
        if (count == 0) { return 0; }
        remaining = remaining - count;
    }

    // Distinguish an exactly full source from an oversized one.
    const extra = newBuffer();
    const count = tryReadChunk(file, 1, extra);
    if (count == 0) { return 0; }
    truncateBytes(output, start);
    if (count < 0) { return -count; }
    return 5;
}
