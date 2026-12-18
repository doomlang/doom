import { adjusted } from "./math.dm";
import { offset } from "./details/offset";

function main(): i32 {
    return adjusted(40) + offset();
}
