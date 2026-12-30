struct Holder { item: &i32; }

function dangling(): str {
    const text = String.from("x");
    return text.asStr(); //! 'text' does not live long enough for this borrow
}
function localReference(): &i32 {
    const x = 5;
    return &x; //! 'x' does not live long enough for this borrow
}
function takes(text: String): void { println(text); }
function useAfterMove(): void {
    const text = String.from("a");
    takes(text);
    println(text); //! 'text' was moved and can no longer be used
}
function moveInLoop(): void {
    const text = String.from("a");
    for (const i of 0..2) {
        takes(text); //! 'text' was moved and can no longer be used
    }
}
function maybeMoved(condition: bool): void {
    const text = String.from("a");
    if (condition) { takes(text); }
    takes(text); //! 'text' was moved and can no longer be used
}
function invalidated(): void {
    let items = Vector.from([1, 2]);
    const first = &items[0];
    items.push(3); //! 'items' cannot be changed, moved, or mutably borrowed while it is borrowed
    println(*first);
}
function push(out: &mut Vector<&i32>, x: &i32): void { out.push(x); }
function outlives(): void {
    let items = Vector<&i32>.new();
    {
        const x = 5;
        push(&mut items, &x); //! 'x' does not live long enough for this borrow
    }
    println(items.length);
}
function changedWhileBorrowed(): void {
    let items = Vector<&i32>.new();
    let x = 5;
    push(&mut items, &x);
    x = 6; //! 'x' cannot be changed, moved, or mutably borrowed while it is borrowed
    println(items.length);
}
function twoWriters(): void {
    let x = String.from("a");
    const a = &mut x;
    const b = a;
    b.push("1");
    a.push("2"); //! 'a' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
    b.push("3");
}
function throughMap(): void {
    let map = Map<String, i32>.new();
    map.set(String.from("a"), 1);
    const entry = map.get("a")!;
    map.set(String.from("b"), 2); //! 'map' cannot be changed, moved, or mutably borrowed while it is borrowed
    println(*entry);
}
function closureHoldsBorrow(): void {
    let n = 1;
    const change = () => { n += 1; };
    change();
    n = 5; //! 'n' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
    change();
}
function movedField(): void {
    const pair = (String.from("a"), String.from("b"));
    takes(pair.0);
    takes(pair.1);
    takes(pair.0); //! 'pair' was moved and can no longer be used
}
function changedWhileIterating(): void {
    let items = Vector.from([1]);
    for (const x of &items) {
        items.push(*x); //! 'items' cannot be changed, moved, or mutably borrowed while it is borrowed
    }
}
function both(a: &mut i32, b: &mut i32): void {}
function sameTwice(): void {
    let v = 1;
    both(&mut v, &mut v); //! 'v' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
}
function inStruct(): Holder {
    const n = 3;
    return Holder { item: &n }; //! 'n' does not live long enough for this borrow
}
function collect(map: &Map<String, i32>): Vector<&String> {
    let out = Vector<&String>.new();
    for (const key of map.keys()) { out.push(key); }
    return out;
}
function throughCall(): void {
    let map = Map<String, i32>.new();
    const keys = collect(&map);
    map.clear(); //! 'map' cannot be changed, moved, or mutably borrowed while it is borrowed
    println(keys.length);
}

// These are fine.
function longest(a: str, b: str): str { return a.length > b.length ? a : b; }
function copied(): void {
    let items = Vector.from([1, 2]);
    const first = *(&items[0]);
    items.push(3);
    println(first);
}
function reborrowed(): void {
    let x = String.from("a");
    const a = &mut x;
    const b = a;
    b.push("1");
    a.push("2");
    println(x);
}
function unchanged(): void {
    const map = Map<String, i32>.new();
    const keys = collect(&map);
    println(keys.length);
}
function copiedElements(): str {
    let best = "";
    for (const word of ["a", "b"]) { best = *word; }
    return best;
}
function escapingElement(): &str {
    for (const word of ["a", "b"]) { return word; } //! does not live long enough
    panic("none");
}

struct Chain { value: i32; next: Vector<Chain>; }
function lastValue(start: &mut Chain): &mut i32 {
    let at = start;
    while (at.next.length > 0) { at = at.next.atMut(0); }
    return &mut at.value;
}
function staleCursor(start: &mut Chain): void {
    let at = start;
    const first = &mut at.value;
    at = at.next.atMut(0);
    at.value = 1;
    *first = 2;
    const second = &mut at.value;
    at.value = 3; //! while it is mutably borrowed
    *second = 4;
}

function borrowedClosure(amount: i32): (i32) => i32 {
    return (x) => x + amount; //! does not live long enough
}
function movedCapture(): void {
    const text = String.from("a");
    const show = move () => println(&text);
    show();
    println(text); //! was moved
}
function ownedBorrow(): move () => i32 {
    const x = 1;
    const r = &x; //! does not live long enough
    return move () => *r;
}
function borrowedType(amount: i32): (i32) => i32 {
    return move (value) => value + amount; //! a temporary value does not live long enough
}
function unset(early: bool): i32 {
    let number: i32;
    if (early) { number = 1; }
    let other: String;
    println(&other); //! 'other' may not have a value yet
    let table: [i32; 2];
    table[0] = 1; //! 'table' may not have a value yet
    return number; //! 'number' may not have a value yet
}

struct Outer { others: Vector<Inner>; }
struct Inner { back: Vector<Outer>; text: str; }

function typesInCircles(): Outer {
    const text = String.from("gone");
    let outer = Outer { others: Vector.new() };
    outer.others.push(Inner { back: Vector.new(), text: text.asStr() }); //! 'text' does not live long enough for this borrow
    return outer;
}
