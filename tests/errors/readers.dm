// A function that only reads leaves the value to others, until something changes it.
struct Shelf { books: Vector<i32>; }

function top(shelf: &Shelf): &i32 { return &shelf.books[0]; }

function sell(shelf: &mut Shelf): i32 {
    const first = top(shelf);
    shelf.books.clear(); //! 'shelf.books' cannot be changed, moved, or mutably borrowed while it is borrowed
    return *first;
}

function rest(items: []i32): []i32 { return items[1..]; }

function shift(items: []mut i32): i32 {
    const others = rest(items);
    items[1] = 0; //! 'items' cannot be changed, moved, or mutably borrowed while it is borrowed
    return others[0];
}

function copy(to: []mut i32, from: []i32): void { to[0] = from[1]; }

function mix(items: []mut i32): void {
    copy(items, rest(items)); //! 'items' cannot be changed, moved, or mutably borrowed while it is borrowed
}

function main(): void {
    let shelf = Shelf { books: Vector.from([1]) };
    println(sell(&mut shelf));
    let items = [1, 2, 3];
    println(shift(&mut items));
    mix(&mut items);
}
