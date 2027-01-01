import { assertEqual, assertNear, assertText } from "std/testing";

test "equal values pass" {
    assertEqual([1, 2, 3].toVector(), [1, 2, 3].toVector());
    assertEqual("left".length, 4);
    assertText(`${1}\n2`, "1\n2");
    assertNear(0.1 + 0.2, 0.3, 0.000001);
    assertNear(1.0 / 0.0, 1.0 / 0.0, 0.0);
}

test "values of different types that compare" {
    const list = Vector.of([1, 2]);
    assertEqual(`a${1}`, "a1");
    assertEqual("a1", `a1`);
    assertEqual(2, list.length);
    assertEqual(list.length, 2);
    assertEqual(list.get(7), null);
}
