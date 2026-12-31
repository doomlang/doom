// Patterns for lists have to fit the type and cover every length.
function lists(values: []i32, pair: [i32; 2], text: str): void {
    match (values) { [] => {}, [_] => {} } //! does not cover lists with more than 1 element
    match (values) { [] => {}, [_, _, ..] => {} } //! does not cover every list with 1 element
    match (values) { [1, ..] => {}, [] => {} } //! does not cover every list with 1 element
    match (pair) { [a, b, c] => {}, _ => {} } //! this pattern does not match [i32; 2]
    match (pair) { [a, ..] => { println(a); } }
    if (text is [a, ..]) { println(a); } //! this pattern does not match str
    if (values is ["a"]) { println("a"); } //! i32
}
