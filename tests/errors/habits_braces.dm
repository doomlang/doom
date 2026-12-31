// Bodies without braces, and names from other languages.
function sign(value: i32): i32 {
    if (value < 0) return -1; //! write braces around what follows 'if'
    let count = value;
    while (count > 9) count /= 10; //! write braces around what follows 'while'
    for (const _ of 0..2) count += 1; //! write braces around what follows 'for'
    for (let i = 0; i < 2; i++) count += i; //! write braces around what follows 'for'
    if (count > 0) { count = 1; }
    else count = 2; //! write braces around what follows 'else'
    return count;
}

function main(): void { println(sign(1)); }
