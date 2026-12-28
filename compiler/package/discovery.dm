import { byteLength, newBuffer, truncateBytes } from "std/bytes";
import { directoryEntry, listDirectory } from "std/files";
import { appendBytes, appendRange } from "std/buffer";
import { compareVersions, matchesRequirement, validRequirement } from "std/semver";

// 0 selected, 1 no match, 2 bad requirement, 3 unreadable or oversized index.
export function discoverVersion(path: &ByteBuffer, req: &ByteBuffer, output: &mut ByteBuffer): i32 {
    if (!validRequirement(&req, 0, byteLength(req))) { return 2; }
    const entries = newBuffer();
    if (listDirectory(&path, &mut entries) != 0) { return 3; }
    const best = newBuffer();
    const candidate = newBuffer();
    let offset = 0;
    let count = 0;
    while (offset < byteLength(entries)) {
        const entry = directoryEntry(&entries, offset);
        count = count + 1;
        if (entry.kind == 0 || count > 1024) { return 3; }
        if (entry.kind == 2 && matchesRequirement(&req, 0, byteLength(req), &entries, entry.begin, entry.end)) {
            truncateBytes(candidate, 0);
            appendRange(&entries, entry.begin, entry.end, &mut candidate);
            if (byteLength(best) == 0 || compareVersions(&candidate, &best) > 0) {
                truncateBytes(best, 0);
                appendBytes(&candidate, &mut best);
            }
        }
        offset = entry.end;
    }
    if (byteLength(best) == 0) { return 1; }
    if (!appendBytes(&best, &mut output)) { return 3; }
    return 0;
}
