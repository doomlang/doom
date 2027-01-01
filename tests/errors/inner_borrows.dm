// What a method stores behind a reference inside of its value, and what it
// returns from there, stays borrowed.
struct Note { value: String; view: str; }

struct Holder { note: &mut Note; }

struct Pair { note: &mut Note; text: str; }

extend Holder {
    function tie(self: &mut Holder): void { self.note.view = self.note.value.asStr(); }
}

extend Pair {
    function link(self: &mut Pair): void { self.note.view = self.text; }
    function view(self: &Pair): str { return self.note.view; }
    function both(self: &mut Pair): str {
        self.note.view = self.text;
        return self.note.view;
    }
    function swap(self: &mut Pair, text: str): str {
        const old = self.note.view;
        self.note.view = text;
        return old;
    }
}

function note(): Note { return Note { value: `abc`, view: "" }; }

function item(list: &mut Vector<&mut Note>): &mut String { return &mut list[0].value; }

function tied(): void {
    let one = note();
    let holder = Holder { note: &mut one };
    holder.tie();
    one.value.push("x"); //! 'one.value' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
    println(one.view); //! 'one.view' cannot be used while it is mutably borrowed
}

function linked(): void {
    let one = note();
    {
        const text = `gone`;
        let pair = Pair { note: &mut one, text: text.asStr() }; //! 'text' does not live long enough
        pair.link();
    }
    println(one.view); //! 'one.view' cannot be used while it is mutably borrowed
}

function returned(): void {
    let one = note();
    let result = "";
    {
        const text = `gone`;
        let pair = Pair { note: &mut one, text: text.asStr() }; //! 'text' does not live long enough
        result = pair.both();
    }
    println(result);
}

function listed(): void {
    let one = note();
    let list: Vector<&mut Note> = Vector.new();
    list.push(&mut one);
    const text = item(&mut list);
    one.value = `x`; //! 'one.value' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
    text.push("x");
}

function fine(): void {
    let one = note();
    let pair = Pair { note: &mut one, text: "" };
    const old = pair.swap("x");
    const view = pair.view().length;
    one.value.push(old);
    one.view = "c";
    println(`${old}${view}${one.value}${one.view}`);
}

function main(): void {
    tied();
    linked();
    returned();
    listed();
    fine();
}
