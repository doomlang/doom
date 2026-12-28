import { byteAt, byteLength, newBuffer, pushByte, truncateBytes } from "std/bytes";
import { tryCanonicalPath, tryReadFile } from "std/fs";
import { listDirectory, makeDirectory, writeFileNew } from "std/files";
import { appendBytes, appendRange, bytesEqual, repeatByte } from "std/buffer";
import { readWord } from "../frontend/arena.dm";
import { validateManifest } from "./metadata.dm";
import { registrySnapshot, verifyRegistry } from "./registry.dm";

function joined(root: &ByteBuffer, relative: &ByteBuffer, begin: i32, end: i32,
                output: &mut ByteBuffer): bool {
    if (byteLength(root) == 0 || byteLength(root) + end - begin > 4096 ||
        !appendBytes(&root, &mut output)) { return false; }
    if (byteAt(output, byteLength(output) - 1) != 47) { pushByte(output, 47); }
    return appendRange(&relative, begin, end, &mut output);
}

function parents(stage: &ByteBuffer, paths: &ByteBuffer, start: i32, end: i32, directory: &mut ByteBuffer): bool {
    let pos = start;
    while (pos < end) {
        if (byteAt(paths, pos) == 47) {
            truncateBytes(directory, 0);
            if (!joined(&stage, &paths, start, pos, &mut directory)) { return false; }
            const status = makeDirectory(&directory);
            if (status != 0 && status != 2) { return false; }
        }
        pos = pos + 1;
    }
    return true;
}

function publishable(stage: &ByteBuffer): bool {
    const suffix = [100, 111, 111, 109, 46, 116, 111, 109, 108];
    const leaf = newBuffer();
    let i = 0;
    while (i < suffix.length) { pushByte(leaf, suffix[i]); i = i + 1; }
    const path = newBuffer();
    const manifest = newBuffer();
    if (!joined(&stage, &leaf, 0, byteLength(leaf), &mut path) || tryReadFile(path, 1048576, manifest) != 0) {
        return false;
    }
    const aliases = newBuffer();
    const identity = newBuffer();
    const requirements = newBuffer();
    const locations = newBuffer();
    const values = newBuffer();
    repeatByte(0, 24, &mut identity);
    if (!validateManifest(&manifest, &mut aliases, &mut identity, &mut requirements, &mut locations, &mut values).valid ||
        readWord(&identity, 12) == 0) { return false; }
    i = 0;
    while (i < byteLength(locations)) {
        if (readWord(&locations, i) != 8) { return false; }
        i = i + 12;
    }
    return true;
}

// The driver creates a private staging directory and owns its cleanup.
export function stageRelease(source: &ByteBuffer, target: &ByteBuffer): bool {
    const root = newBuffer();
    const stage = newBuffer();
    const contents = newBuffer();
    if (tryCanonicalPath(source, root) != 0 || tryCanonicalPath(target, stage) != 0 ||
        bytesEqual(&root, &stage) || listDirectory(&stage, &mut contents) != 0 || byteLength(contents) != 0) {
        return false;
    }
    const paths = newBuffer();
    const files = newBuffer();
    const expected = newBuffer();
    if (!registrySnapshot(&root, &mut paths, &mut files, &mut expected)) { return false; }
    const input = newBuffer();
    const destination = newBuffer();
    const directory = newBuffer();
    let offset = 0;
    while (offset < byteLength(files)) {
        const start = readWord(&files, offset);
        const end = start + readWord(&files, offset + 4);
        truncateBytes(contents, 0);
        truncateBytes(input, 0);
        truncateBytes(destination, 0);
        if (!joined(&root, &paths, start, end, &mut input) ||
            tryReadFile(input, 1048576, contents) != 0 ||
            !parents(&stage, &paths, start, end, &mut directory) ||
            !joined(&stage, &paths, start, end, &mut destination) ||
            writeFileNew(&destination, &contents) != 0) { return false; }
        offset = offset + 8;
    }
    return verifyRegistry(&stage, &expected) && publishable(&stage);
}
