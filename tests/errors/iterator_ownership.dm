// References that iterators give away borrow from the list, not only from the
// iterator.
struct Item { id: i32; }

function change(): void {
    let items = Vector<Item>.of([{ id: 1 }, { id: 2 }]);
    const found = items.iterateMut().find((item) => item.id == 2)!;
    items.push({ id: 3 }); //! 'items' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
    found.id = 5;
}

// The same for unsafe code that makes a reference from a pointer it holds.
struct View { items: []i32; }
extend View {
    function first(self: &View): &i32 { return unsafe { &*self.items.pointer }; }
}

function read(): void {
    let items = Vector<i32>.of([1]);
    const view = View { items: items.asSlice() };
    const first = view.first();
    items.push(2); //! 'items' cannot be changed, moved, or mutably borrowed while it is borrowed
    println(*first);
}

function main(): void {
    change();
    read();
}
