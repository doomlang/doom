// Checks for tests that show both values when they fail.
import { inspect } from "./debug.dm";

// Fail unless two values are equal. The first is the one the test looks at.
// A `String` and a `str` can be compared too.
@caller
export function assertEqual<T extends Equal = U, U extends Equal = T>(actual: &T, expected: &U): void {
    if (actual == expected) { return; }
    panic(`the values differ\n  expected ${inspect(expected)}\n     found ${inspect(actual)}`);
}

// Fail unless two texts are equal, and show the first line that differs.
@caller
export function assertText(actual: str, expected: str): void {
    if (actual == expected) { return; }
    let found = actual.split("\n");
    let wanted = expected.split("\n");
    let line = 1;
    while (true) {
        const left = found.next();
        const right = wanted.next();
        if (left != right) {
            const shown = (text: str | null): String => text == null ? String.from("the end of the text") : inspect(&text!);
            panic(`the texts differ in line ${line}\n  expected ${shown(right)}\n     found ${shown(left)}`);
        }
        line += 1;
    }
}

// Fail unless two numbers are at most `tolerance` apart.
@caller
export function assertNear(actual: f64, expected: f64, tolerance: f64): void {
    if (actual == expected || (actual - expected).abs() <= tolerance) { return; }
    panic(`expected ${expected}, give or take ${tolerance}, found ${actual}`);
}
