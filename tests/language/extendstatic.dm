// Functions without `self` in an `extend` block, with inferred type arguments.
import { assertEqual } from "std/testing";

struct Grid<T> {
    cells: Vector<T>;
    width: usize;
}

extend<T extends Copy> Grid<T> {
    function filled(fill: T, width: usize, height: usize): Grid<T> {
        let cells: Vector<T> = Vector.new();
        for (const _ of 0..width * height) { cells.push(fill); }
        return Grid { cells: cells, width: width };
    }

    function get(self: &Grid<T>, x: usize, y: usize): T { return self.cells[y * self.width + x]; }
}

extend<T> Grid<T> {
    function empty(): Grid<T> { return Grid { cells: Vector.new(), width: 0 }; }
}

extend Grid<bool> {
    function flags(value: bool): Grid<bool> { return Grid.filled(value, 2, 1); }
}

test "infers the type from the arguments" {
    const grid = Grid.filled(7, 3, 2);
    assertEqual(grid.get(2, 1), 7);
    assertEqual(Grid.filled("a", 1, 1).get(0, 0), "a");
}

test "infers the type from the expected type" {
    const small: Grid<u8> = Grid.filled(255, 1, 1);
    assertEqual(small.get(0, 0), 255 as u8);
    const none: Grid<String> = Grid.empty();
    assert(none.cells.isEmpty());
}

test "finds functions of one instance" {
    assert(Grid.flags(true).get(1, 0));
}
