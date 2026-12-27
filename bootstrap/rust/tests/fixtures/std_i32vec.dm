import { newBuffer, pushByte } from "std/bytes";
import { vectorLength, vectorGet, vectorPush, vectorSet, vectorPop, vectorSwap, vectorClear } from "std/i32vec";

function main(): i32 {
    const values = newBuffer();
    if (vectorPop(&mut values).valid || vectorGet(&values, 0).valid) { return 1; }
    if (!vectorPush(&mut values, -2147483648) || !vectorPush(&mut values, 42)) { return 2; }
    if (!vectorSwap(&mut values, 0, 1) || vectorSwap(&mut values, 0, 2)) { return 3; }
    if (vectorPop(&mut values).value != -2147483648 || !vectorSet(&mut values, 0, 41)) { return 4; }
    if (vectorLength(&values) != 1 || vectorGet(&values, 0).value != 41) { return 5; }
    vectorClear(&mut values);
    pushByte(values, 0);
    if (vectorLength(&values) != -1 || vectorPush(&mut values, 42)) { return 6; }
    return 42;
}
