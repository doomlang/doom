// A pattern takes a value apart, unless it looks at a reference.
function main(): void {
    const name: String | null = Some("a".toString());
    const size = match (name) { Some(text) => text.length, null => 0 }; //! it was moved here, write '&name' to only look at it
    println(name.isSome()); //! 'name' was moved and can no longer be used
    const other: String | null = Some("b".toString());
    if (&other is Some(text) && text.length > size) { println(other.isSome()); }
}
