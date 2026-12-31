struct Heavy {
    name: String;
}

struct Grid<T> {
    cells: Vector<T>;
}

extend<T extends Copy> Grid<T> {
    function filled(fill: T): Grid<T> { return Grid { cells: Vector.from([fill]) }; }
}

function main() {
    const heavy = Heavy { name: "a".toString() };
    const _ = Grid.filled(heavy); //! Grid<Heavy> has no function 'filled', Heavy does not implement Copy
}
