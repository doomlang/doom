// References stored through other references must outlive what holds them.
struct Names { list: Vector<str>; last: str; }
struct Access { names: &mut Names; }

extend Access {
    function add(self: &mut Access, name: str): void { self.names.list.push(name); }
    function keep(self: &mut Access, name: str): void { self.names.last = name; }
    function both(self: &mut Access, name: str): void { self.keep(name); }
}

function empty(): Names { return { list: Vector.new(), last: "" }; }

function added(): void {
    let names = empty();
    {
        const text = `text`;
        let access = Access { names: &mut names };
        access.add(&text); //! 'text' does not live long enough for this borrow
    }
    println(names.list.length);
}

function kept(): void {
    let names = empty();
    {
        const text = `text`;
        let access = Access { names: &mut names };
        access.both(&text); //! 'text' does not live long enough for this borrow
    }
    println(names.last);
}

function pushAll(lists: &mut Vector<&mut Vector<str>>, text: str): void {
    for (const list of lists.iterateMut()) { list.push(text); }
}

function listed(): void {
    let names = Vector<str>.new();
    {
        const text = `text`;
        let lists = Vector.of([&mut names]);
        pushAll(&mut lists, &text); //! 'text' does not live long enough for this borrow
    }
    println(names.length);
}

function visited(): void {
    let names = Vector<str>.new();
    {
        const text = `text`;
        const texts = [1, 2].iterate().map((_) => { names.push(&text); return 1; }).count(); //! 'text' does not live long enough for this borrow
        println(texts);
    }
    println(names.length);
}

function main(): void {
    added();
    kept();
    listed();
    visited();
}
