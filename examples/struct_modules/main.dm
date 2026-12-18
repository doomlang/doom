import { Pair, swap } from "./model.dm";

function main(): i32 {
    const original: Pair = Pair { left: 0, right: 42 };
    return swap(original).left;
}
