import { offset } from "./details/offset.dm";

export function adjusted(value: i32): i32 {
    return value + offset();
}

function main(): i32 {
    return 17;
}
