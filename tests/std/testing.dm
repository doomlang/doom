import { assertEqual, assertNear, assertText } from "std/testing";

test "equal values pass" {
    assertEqual([1, 2, 3].toVector(), [1, 2, 3].toVector());
    assertEqual("left".length, 4);
    assertText(`${1}\n2`, "1\n2");
    assertNear(0.1 + 0.2, 0.3, 0.000001);
    assertNear(1.0 / 0.0, 1.0 / 0.0, 0.0);
}
