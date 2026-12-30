// Reference pages from source files.
import { supported, Workspace } from "./workspace.dm";

const SOURCE = `// Shapes.
import { sin } from "std/math";

// A circle
// with a radius.
export struct Circle {
    radius: f32;
    private cache: f32;

    // Its area.
    function area(self: &Circle): f32 {
        return self.radius;
    }

    private function hidden(self: &Circle): void {}
}

function internal(): void {}

export function long(
    first: i32,
    second: i32,
): void {}
`;

const PAGE = `## lib/shapes

Shapes.

### Circle

~~~doom
export struct Circle {
    radius: f32;
}
~~~

A circle
with a radius.

- ~function area(self: &Circle): f32~  
  Its area.

~~~doom
export function long(first: i32, second: i32): void
~~~

`;

test "exported declarations are described" {
    if (!supported()) { return; }
    const space = Workspace.new("document");
    space.write("lib/shapes.dm", SOURCE);
    const page = space.doom(".", ["doc", "lib"]);
    assert(page != null && page!.replace("`", "~") == PAGE, "the page differs");
}
