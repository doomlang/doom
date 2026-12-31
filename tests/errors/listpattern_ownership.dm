// Names in patterns for lists refer to the elements.
function same(values: &mut [i32; 3], i: usize): void {
    const a = &mut values[1];
    const b = &mut values[1]; //! cannot be changed, moved, or mutably borrowed
    *a = 1;
    *b = 2;
    const c = &mut values[0];
    const d = &mut values[i]; //! cannot be changed, moved, or mutably borrowed
    *c = 1;
    *d = 2;
}

function kept(): void {
    let names = Vector.from(["a".toString()]);
    if (&names is [first, ..]) {
        names.clear(); //! cannot be changed
        println(first);
    }
    match (&mut names) {
        [first, .., last] => { //! mutably borrowed
            first.push("a");
            last.push("b");
        },
        _ => {},
    }
}
