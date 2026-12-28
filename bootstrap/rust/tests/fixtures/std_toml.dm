import { argBytes, byteLength, newBuffer } from "std/bytes";
import { bytesEqual } from "std/buffer";
import { decodeTomlString, tomlMultiline, tomlStringEnd } from "std/toml";

function main(): i32 {
    const input = argBytes(0);
    const expected = argBytes(1);
    const invalid = argBytes(2);
    const literal = argBytes(3);
    const literalExpected = argBytes(4);
    const output = newBuffer();
    if (decodeTomlString(&input, 0, byteLength(input), &mut output) < 0 || !bytesEqual(&output, &expected)) { return 1; }
    if (decodeTomlString(&invalid, 0, byteLength(invalid), &mut output) >= 0 || !bytesEqual(&output, &expected)) { return 2; }
    const raw = newBuffer();
    if (decodeTomlString(&literal, 0, byteLength(literal), &mut raw) < 0 || !bytesEqual(&raw, &literalExpected)) { return 3; }
    const multiline = argBytes(5);
    const multilineExpected = argBytes(6);
    const decoded = newBuffer();
    if (decodeTomlString(&multiline, 0, byteLength(multiline), &mut decoded) < 0 ||
        !bytesEqual(&decoded, &multilineExpected)) { return 4; }
    if (tomlMultiline(&multiline, 0, -2147483648) ||
        tomlStringEnd(&multiline, -1, byteLength(multiline)) >= 0) { return 5; }
    return 42;
}
