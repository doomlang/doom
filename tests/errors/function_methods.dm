// Methods called like functions, and functions with other names.
import { readText } from "std/fs";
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

function ignore(): void {
    _ = "12".parseI64(); //! write 'const _ = ...' to ignore a value
}

function build(): void {
    const sizes: Map<str, i32> = {}; //! the fields of 'Map' are private, call 'Map.new(...)'
    const port: i64 = "a".parseI64().unwrapOr(1); //! write 'value ?? other'
    const text = readText("a").unwrapOrElse((_) => String.new()); //! write 'match (result) { Ok(value) => value, Err(error) => ... }'
}

struct Mail { body: String; }

function send(mail: &Mail): void {
    println(mail.body()); //! String is not callable, 'body' is a field
}

function order(): void {
    let list = [2, 1].toVector();
    const sorted = list.sort(); //! this expression has no value, 'sort' changes what it is called on
}
