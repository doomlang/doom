import { argBytes, byteLength } from "std/bytes";
import { validVersion, validRequirement } from "std/semver";

function main(): i32 {
    const good = argBytes(0);
    const leading = argBytes(1);
    const overflow = argBytes(2);
    const empty = argBytes(3);
    if (!validVersion(&good, 0, byteLength(good))) { return 1; }
    if (validVersion(&leading, 0, byteLength(leading))) { return 2; }
    if (validVersion(&overflow, 0, byteLength(overflow))) { return 3; }
    if (validVersion(&empty, 0, byteLength(empty))) { return 4; }
    const comparators = argBytes(4);
    const badRange = argBytes(5);
    if (!validRequirement(&comparators, 0, byteLength(comparators))) { return 5; }
    if (validRequirement(&badRange, 0, byteLength(badRange))) { return 6; }
    return 42;
}
