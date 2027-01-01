// Formats of values in templates.
function main(): void {
    const count = 1;
    println(`${count:.2}`); //! only 'f32' and 'f64' have decimal places, this is i32
    println(`${"a":5.1}`); //! only 'f32' and 'f64' have decimal places, this is str
    println(`${1.5:x}`); //! only integers have a notation, this is f64
    println(`${"a":4c}`); //! only integers have a notation, this is str
}
