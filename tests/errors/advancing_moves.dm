function main(): void {
    let first = "a\nb\nc".lines();
    println(first.take(1).count());
    println(first.next() ?? "-"); //! 'first' was moved and can no longer be used
    let second = "a\nb".lines();
    for (const line of second) { println(line); }
    println(second.next() ?? "-"); //! 'second' was moved and can no longer be used
    let last = "".lines();
    {
        const text = `a\nb\nc`;
        last = text.lines(); //! 'text' does not live long enough for this borrow
        println((&mut last).take(1).count());
    }
    println(last.next() ?? "-");
}
