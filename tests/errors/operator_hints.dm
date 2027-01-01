// Messages about operators that say what to write instead.
import { Cell, Rc } from "std/box";

struct Person { name: String; age: u32; }

function main(): void {
    let people = Vector<Person>.new();
    people.sortBy((a, b) => b.age - a.age); //! expected i32, found u32, order values with 'b.age.compare(&a.age)'
    people.sortBy((a, b) => a.name < b.name); //! expected i32, found bool, order values with 'a.name.compare(&b.name)'
    people.sortBy((a, b) => a.name > b.name); //! order values with 'b.name.compare(&a.name)'
    let sizes: Vector<f64> = Vector.of([3.5, 1.0]);
    sizes.sortBy((a, b) => *a - *b); //! expected i32, found f64, order values with 'a.compare(b)'
    const plain = (size: u32): i32 => size - 1; //! expected i32, found u32, convert it with 'as i32'
    println(plain(1));
    const count = Rc.new(Cell.new(1));
    println(count + 1); //! operator '+' needs Rc<Cell<i32>> to implement Add, take its value with '.get().get()'
    println(count.get() + 1); //! operator '+' needs Cell<i32> to implement Add, take its value with '.get()'
    println(people + people); //! operator '+' needs Vector<Person> to implement Add
}
