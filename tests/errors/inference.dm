// Variables whose types nothing decides, or two things differently.
import { Rc } from "std/box";

function main(): void {
    const unused = Rc.new(Vector.new()); //! the type arguments of 'Vector' cannot be inferred here, write them as in 'Vector<...>'
    const empty = Map.new(); //! the type arguments of 'Map' cannot be inferred here, write them as in 'Map<...>'
    println(empty.length);
    const never = null; //! the type of 'null' cannot be inferred here
    println(never == null);
    let mixed = Vector.new();
    mixed.push("a");
    mixed.push(1); //! expected str, found i32
    let broken = Vector.new(); //! the type arguments of 'Vector' cannot be inferred here, write them as in 'Vector<...>'
    broken.push(missing); //! unknown name 'missing'
    let sizes = Vector.new();
    sizes.push(sizes.length);
    const size: u8 = sizes[0]; //! expected u8, found usize, convert it with 'as u8'
}
