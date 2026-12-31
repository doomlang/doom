// Errors that explain what other languages write differently.
import { Owned } from "std/box";

enum Token { Number(value: f64), End }

struct Point { x: i32; y: i32; }

function main(): void {
    const values = [1, 2, 3];
    const total = values.iterate().map((x) => missing(x)).collect(); //! unknown name 'missing'
    println(total.length);
    const found = values.iterate().position((x) => *x == 2); //! did you mean 'findIndex'
    println(found ?? 0);
    const items: []Unknown = []; //! unknown type 'Unknown'
    println(items.iterate().count());
    unreachable(); //! use 'panic(...)' with a reason
}
