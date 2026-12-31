// Names of patterns in conditions are borrowed and moved like others.
enum Shape { Circle(radius: i32), Named(name: String), Empty }

function make(): String | null { return "a".toString(); }

function moved(): void {
    let shape = Shape.Named("a".toString());
    if (shape is Named(name)) { println(name); }
    if (shape is Named(name)) { println(name); } //! 'shape' was moved
}

function changed(): void {
    let shape = Shape.Named("b".toString());
    if (&shape is Named(name)) {
        shape = Shape.Empty; //! 'shape' cannot be changed
        println(name);
    }
}

function ended(): void {
    let keep = "z";
    if (make() is Some(text)) { keep = text.asStr(); } //! does not live long enough
    println(keep);
}

function repeated(): void {
    let shape = Shape.Named("b".toString());
    while (shape is Named(name)) { println(name); } //! 'shape' was moved
}

function missed(first: String | null, second: String | null): String {
    if (first is Some(a) && second is Some(b)) { return `${a}${b}`; }
    return first ?? "none".toString(); //! 'first' was moved
}
