struct Grid<T, const N: usize> { items: [T; N]; }
function take<T, const N: usize>(items: [T; N]): void {}
function first(grid: Grid<3, i32>): void {} //! 'T' stands for a type, found 3
function second(grid: Grid<i32, u8>): void {} //! 'N' stands for a number, found u8
function third(items: [i32; 2]): void {
    take<i32, 3>(items); //! expected [i32; 3], found [i32; 2]
    take<3, 3>(items); //! 'T' stands for a type, found 3
    const grid: Grid<i32, 2> = Grid<i32, 3> { items: [1, 2, 3] }; //! expected Grid<i32, 2>, found Grid<i32, 3>
}
function fourth<const N: usize>(): void {
    const value: N = 1; //! expected a type, found a number
}
function main(): void {
    fourth<4>();
    const grid: Grid<i32, 5000000000> = 1; //! a type argument is out of range
}
