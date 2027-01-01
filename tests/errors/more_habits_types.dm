function length(name: &String): usize { return name.length; }

function broken(): Result<void, Error> { //! unknown type 'Error'
    const number = "1".parseI64()?;
    println(number);
    return Ok();
}

function main(): void {
    unclear();
    parts();
    const sizes: Map<str, i32> = Map.new();
    if (3 < sizes.get("a") ?? 4) { println("less"); } //! '<' comes before '??', use parentheses: '< (sizes.get("a") ?? 4)'
    for (const letter of "abc") { println(letter); } //! str cannot be iterated, call 'chars()' for its characters or 'bytes()' for its bytes
    let text = "";
    text.push("a"); //! str has no method 'push', text that grows is a 'String'
    println(length("a")); //! expected &String, found str, write '&value.toString()', or take a 'str' where only text is read
    let count = 1;
    count ??= 2; //! operator '??=' needs an optional value, found i32
}

// Code without a type never disappears in silence.
function unclear(): void {
    let words = []; //! the element type of an empty array cannot be inferred here, a list that grows starts with 'Vector.new()'
    const done = Ok(1); //! the type of 'Ok' cannot be inferred here
    const inner = () => {
        const list = ([], 1); //! the element type of an empty array cannot be inferred here
        return 1;
    };
    println(inner());
}

function parts(): void {
    for (const [i, word] of ["a"].iterate().enumerate()) { println(`${i}${word}`); } //! this pattern does not match (usize, &str), the parts of a tuple stand in parentheses
    for (const (i, word) of ["a"].entries()) { println(`${i}${word}`); } //! [str; 1] has no method 'entries', write 'iterate().enumerate()'
}
