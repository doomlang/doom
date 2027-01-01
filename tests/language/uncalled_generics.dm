// Functions that nothing calls and that are right for some types. They must
// not be reported, since DOOM only knows the rest when something calls them.
struct Named { name: String; }

function nameOf<T>(value: &T): str { return value.name; }
function total<T>(list: []T, zero: T): T {
    let sum = zero;
    for (const item of list) { sum += *item; }
    return sum;
}
function call<T, R>(value: T, change: (T) => R): R { return change(value); }
function parsed<T>(text: str): T | null { return text.parseInteger<T>(); }
function chosen<T extends Display>(value: T, other: T, first: bool): String {
    const list = Vector.of([value, other]);
    return first ? `${list[0]}` : list.iterate().map((item) => item.toString()).join(", ");
}
function firstOf<I extends Iterator<T>, T>(items: I): T | null {
    let rest = items;
    return rest.next();
}
function size<T>(): usize { return sizeOf<T>() * 2; }
function kind<T>(value: T): i32 {
    return match (value) { 1 => 10, _ => 20 };
}
function isBig<T>(value: T): bool { return value > 100 && (value as i64) < 1000; }
struct Pair<A, B> {
    left: A;
    right: B;

    function swap(self: Pair<A, B>): Pair<B, A> { return Pair { left: self.right, right: self.left }; }
    function isSame(self: &Pair<A, B>): bool { return self.left == self.right; }
    function sum(self: &Pair<A, B>): A { return self.left.add(self.right); }
}
extend<T> Pair<T, T> {
    function both(self: Pair<T, T>): [T; 2] { return [self.left, self.right]; }
}
struct Ring<T, const N: usize> {
    items: [T; N];
    at: usize;

    function next(self: &mut Ring<T, N>): &T {
        self.at = (self.at + 1) % N;
        return &self.items[self.at];
    }
}
async function later<T>(value: T): T { return value; }

test "generic functions without calls do no harm" {
    const named = Named { name: "a".toString() };
    assert(named.name == "a");
}
