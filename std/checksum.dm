import { appendRange } from "std/buffer";
import { newBuffer, sha256Bytes, sha256Parts, byteLength, pushByte, pushI32LE } from "std/bytes";
import { appendHex } from "std/hex";

// Append a lowercase hexadecimal SHA-256 digest.
export function appendSha256Hex(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const digest = newBuffer();
    return sha256Bytes(input, digest) == 0 && appendHex(&digest, &mut output);
}

// Parts describe bytes and files without storing file contents in the buffer.
function appendPart(input: &ByteBuffer, begin: i32, end: i32, tag: i32, parts: &mut ByteBuffer): bool {
    if (begin < 0 || end < begin || end > byteLength(input) ||
        end - begin > 1048576 - byteLength(parts) - 5) { return false; }
    pushByte(parts, tag);
    pushI32LE(parts, end - begin);
    return appendRange(&input, begin, end, &mut parts);
}

export function appendChecksumBytes(input: &ByteBuffer, begin: i32, end: i32, parts: &mut ByteBuffer): bool {
    return appendPart(&input, begin, end, 1, &mut parts);
}

// Framed files contribute their u64 little-endian length before their bytes.
export function appendChecksumFile(path: &ByteBuffer, framed: bool, parts: &mut ByteBuffer): bool {
    const length = byteLength(path);
    if (length == 0 || length > 4096) { return false; }
    let kind = 2;
    if (framed) { kind = 3; }
    return appendPart(&path, 0, length, kind, &mut parts);
}

export function appendStreamSha256Hex(parts: &ByteBuffer, output: &mut ByteBuffer): bool {
    const digest = newBuffer();
    return sha256Parts(parts, digest) == 0 && appendHex(&digest, &mut output);
}

// Hash a regular file in chunks and append its lowercase hexadecimal digest.
export function appendFileSha256Hex(path: &ByteBuffer, output: &mut ByteBuffer): bool {
    const parts = newBuffer();
    return appendChecksumFile(&path, false, &mut parts) && appendStreamSha256Hex(&parts, &mut output);
}
