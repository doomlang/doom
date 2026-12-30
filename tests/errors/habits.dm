// Words and names of other languages come with advice.
function names(): void {
    console.log("a"); //! unknown name 'console', use 'println(...)'
    const a: string = ""; //! unknown type 'string', use 'str' for a view of text or 'String' for text that is owned
    const b: boolean = true; //! unknown type 'boolean', use 'bool'
    const c = undefined; //! unknown name 'undefined', use 'null'
    println("a" + "b"); //! operator '+' does not accept str, join text with a template: `${a}${b}`
    const list = [1, 2];
    list.push(3); //! [i32; 2] has no method 'push', its length is fixed, use 'Vector.from([...])'
    list.sort(); //! cannot change 'list' because it is not declared with 'let'
    for (let item of list) { item += 1; } //! operator '+' does not accept &i32, read the number with '*'
}
function last(): i32 { 1 } //! use 'return' to return a value from a function
function closure(): Vector<i32> {
    return [1, 2].map((x) => { const y = *x; y }); //! use 'return' to return a value from a block
}
