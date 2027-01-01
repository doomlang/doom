// Messages that name what allows a change, and the methods of other languages.
import { Map } from "std/map";

struct User { name: String; }
enum Color { Red, Green(value: i32) }
struct Pair<A, B> implements Clone { first: A; second: B; }

function change(users: &mut Vector<User>, map: &mut Map<i32, User>): void {
    users.last()!.name = `b`; //! cannot change data behind &User, call 'lastMut' instead of 'last'
    const user = users.get(0)!;
    user.name = `c`; //! cannot change data behind &User, call 'getMut' instead of 'get'
    map.get(1)!.name.push("x"); //! cannot change data behind &User, call 'getMut' instead of 'get'
}

function read(text: str, users: []User): void {
    println(text.slice(0, 1)); //! str has no method 'slice', write 'value[from..to]'
    println(users.slice(0, 1).length); //! []User has no method 'slice', write 'value[from..to]'
    println(text.bytes()[0].isAlphabetic()); //! u8 has no method 'isAlphabetic', call 'isLetter(...)' of std/ascii
}

function show(): void {
    println(Color.Red); //! Color does not implement Display, declare 'enum Color implements Display'
    println(Vector.of([User { name: `a` }])); //! Vector<User> does not implement Display, declare 'struct User implements Display'
    println(Pair { first: 1, second: 2 } == Pair { first: 1, second: 2 }); //! Pair<i32, i32> does not implement Equal, declare 'struct Pair implements Equal'
}

function main(): void {}

function fill(list: &Vector<i32>, rest: []i32, place: *const i32): void {
    list.push(1); //! cannot change data behind &Vector<i32>, declare 'list: &mut Vector<i32>'
    rest[0] = 1; //! cannot change data behind []i32, declare 'rest: []mut i32'
    unsafe { *place = 1; } //! cannot change data behind *const i32, declare 'place: *mut i32'
}
