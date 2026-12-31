import { Box, Rc } from "std/box";
import { readText } from "std/fs";
import { Match } from "std/regex";
import { Json } from "std/json";
import { Mutex } from "std/sync";

struct Item { name: String; }

function add(item: &Item): i64 { return item.name.length as i64; }
function wrong(items: []Item): Result<void, i32> { return Ok(); }

function conversions(item: Item, count: i32, maybe: i32 | null): void {
    let json = Json.object();
    json.set("count", count); //! expected Json, found i32, call 'toJson()'
    const _ = add(item); //! expected &Item, found Item, borrow it with '&'
    const wide: i64 = count; //! expected i64, found i32, convert it with 'as i64'
    const sure: i32 = maybe; //! use '??' for another value or '!' to stop when it is null
    if (maybe) { println(wide); } //! expected bool, found i32 | null, compare it with 'null'
    if (wrong([])) { println(sure); } //! call 'isOk()'
    const text: String = "a"; //! expected String, found str, write it in backticks or call 'toString()'
    const read: String = readText("a"); //! expected String, found Result<String, IoError>, pass the error on with '?', or stop with 'expect("...")'
    println(`${text}${read}`);
}

function closed(names: &Map<str, String>): void {
    const _ = readText("a").length; //! has no field 'length', pass the error on with '?' first, or stop with 'expect("...")'
    const _ = names.get("a").trim(); //! &String | null has no method 'trim', check it for null first, or use '!' to stop when it is null
}

function moves(items: []Item, names: []String): void {
    const item = items[0]; //! borrow it with '&'
    const name = names[0]; //! borrow it with '&' or copy it with 'clone()'
    const rest = names.filter((name) => !name.isEmpty());
    const _ = items.filter((item) => item.name.isEmpty()); //! 'filter' needs Item to implement Clone
    println(`${name}${item.name}${rest}`);
}
function copies(item: &Item): String { return item.name; } //! cannot move String out of a reference, borrow it with '&' or copy it with 'clone()'
function takes(item: &Item): void {}
function holders(box: Box<Item>, shared: &Rc<Item>): void {
    takes(box); //! expected &Item, found Box<Item>, call 'get()'
    const _ = shared.clone(); //! Rc<Item> has no method 'clone', did you mean 'share'?
}
function changes(shared: &mut Rc<Item>, item: &mut Item): void {
    shared.name.push("a"); //! Rc<Item> shares its value only for reading, put what changes in a 'Cell' or 'Mutex'
    changes(shared, shared.getMut()!);
}
function bytes(items: []u8): usize { return items.length; }
function sends(text: String): void {
    const _ = bytes("a"); //! expected []u8, found str, call 'bytes()'
    const _ = bytes(&text); //! expected []u8, found &String, call 'bytes()'
    println(text, 1); //! 'println' expects 1 argument, found 2, put several values into a template
}
function guarded(mutex: &Mutex<Item>): usize { return mutex.name.length; } //! Mutex<Item> has no field 'name', call 'lock()' first
function sent(value: u32): u32 { return value; }
struct Lazy<T> {
    run: () => T;
    function start(run: () => T): Lazy<T> { return Lazy<T> { run: run }; }
}
function reasons(count: i32): void {
    const _ = Lazy.start(() => sent(count)); //! expected u32, found i32, convert it with 'as u32'
    const _ = Lazy.start(() => absent(count)); //! unknown name 'absent'
}
function found(text: &Match): void {
    const _ = text.text(); //! Match has no method 'text', it has 'start', 'end', 'value', 'group'
}

function fallbacks(result: Result<i32, String>, value: i32 | null): void {
    const _ = result.unwrapOr(1); //! has no method 'unwrapOr', write 'result.ok() ?? other'
    const _ = value.unwrapOr(1); //! has no method 'unwrapOr', write 'value ?? other'
}
function nothing(result: Result<void, String>): void {
    const _ = result.map((_) => 1); //! this function takes 1 parameter, expected none
    const _ = result.map(() => 1);
}
