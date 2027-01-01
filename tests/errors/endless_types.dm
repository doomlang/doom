import { Box } from "std/box";

struct Tree { value: i32; left: Tree | null; } //! Tree contains itself, store it behind a Box
enum List { End, Item(value: i32, next: List) } //! List contains itself, store it behind a Box
struct Pair<T> { first: T; rest: (Pair<T>, i32); } //! Pair contains itself, store it behind a Box
// One message is enough for both.
struct Engine { car: Car; } //! Engine contains itself, store it behind a Box
struct Car { engines: [Engine; 2]; }

// All of these have an end.
struct Fine { all: Vector<Fine>; other: Box<Fine> | null; change: (Fine) => Fine; named: Map<String, Fine>; }
enum Ways<T> { Both(all: Vector<Ways<T>>), One(box: Box<Ways<T>>), None(value: T) }

function main(): void {
    const tree = Tree { value: 1, left: null };
    match (List.End) { End => {}, Item(value) => { println(value + tree.value); } }
}
