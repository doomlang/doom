import { newBuffer, pushByte, byteAt } from "std/bytes";

function main(): i32 {
    const total = newBuffer();
    let outer = 0;
    let score = 0;
    while (outer < 5) {
        outer = outer + 1;
        const row = newBuffer();
        pushByte(row, outer);
        if (outer == 2) {
            const temporary = newBuffer();
            continue;
        }
        let inner = 0;
        while (true) {
            inner = inner + 1;
            const scratch = newBuffer();
            if (inner < 3) { continue; }
            score = score + byteAt(row, 0) * inner;
            break;
            break;
        }
        if (outer == 4) { break; }
    }
    pushByte(total, score + 18);
    return byteAt(total, 0);
}
