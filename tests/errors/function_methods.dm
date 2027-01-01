// Methods called like functions, and functions with other names.
import { ToJson } from "std/json";

struct Point implements ToJson { x: i32; }

function main(): void {
    const point = Point { x: 1 };
    const names = ["a", "b"];
    println(toJson(&point)); //! unknown name 'toJson', write 'point.toJson()'
    let list = [1, 2].toVector();
    push(&mut list, 3); //! unknown name 'push', write 'list.push(3)'
    println(max(list[0], 3)); //! unknown name 'max', write 'list[0].max(3)'
    println(len(names)); //! unknown name 'len', use 'value.length'
    eprintln("a"); //! unknown name 'eprintln', use 'printError' of std/io
}
