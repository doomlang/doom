import { argBytes } from "std/bytes";
import { copyFileNew } from "std/files";

function main(): i32 {
    const source = argBytes(0);
    const target = argBytes(1);
    const missing = argBytes(2);
    const empty = argBytes(3);
    const emptyTarget = argBytes(4);

    const zero = copyFileNew(&source, &target, 0);
    const huge = copyFileNew(&source, &target, 1048577);
    if (zero.status != 4 || zero.copied != 0 || huge.status != 4 || huge.copied != 0) { return 1; }
    const absent = copyFileNew(&missing, &target, 8192);
    if (absent.status != 1 || absent.copied != 0) { return 2; }
    const same = copyFileNew(&source, &source, 8192);
    if (same.status != 2 || same.copied != 0) { return 3; }
    const copied = copyFileNew(&source, &target, 8191);
    if (copied.status != 0 || copied.copied != 1200000) { return 4; }
    const duplicate = copyFileNew(&empty, &target, 1);
    if (duplicate.status != 2 || duplicate.copied != 0) { return 5; }
    const blank = copyFileNew(&empty, &emptyTarget, 1048576);
    if (blank.status != 0 || blank.copied != 0) { return 6; }
    return 42;
}
