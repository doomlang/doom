// Taking an array apart moves or borrows it.
function moved(): void {
    const words = ["a".toString(), "b".toString()];
    const [first, _] = words;
    println(first);
    println(words[1]); //! was moved
}

function dangling(): &i32 {
    const values = [1, 2];
    const [one, _] = &values; //! does not live long enough
    return one;
}

function borrowed(): void {
    let left = 1;
    let right = 2;
    const [a, b] = [&mut left, &mut right];
    left = 3; //! borrowed
    *a += *b;
}
