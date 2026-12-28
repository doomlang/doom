import { newBuffer, sha256Bytes } from "std/bytes";
import { appendHex } from "std/hex";

// Append a lowercase hexadecimal SHA-256 digest.
export function appendSha256Hex(input: &ByteBuffer, output: &mut ByteBuffer): bool {
    const digest = newBuffer();
    return sha256Bytes(input, digest) == 0 && appendHex(&digest, &mut output);
}
