// A format that is none.
function main(): void {
    const count = 1;
    println(`${count:abc}`); //! the format of a value is a side '<', '>', or '^', a width, and decimal places, or 'x', 'X', 'b', 'o', 'c' for integers, as in '>8.2' and '08x'
}
