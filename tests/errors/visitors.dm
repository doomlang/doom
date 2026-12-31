// Functions that see the value of a container must not return references to it.
import { Cell } from "std/box";
import { Mutex, ReadWriteLock } from "std/sync";
struct Point { x: i32; name: String; }
function nameOf(p: &mut Point): str { return p.name.asStr(); }
function pass<R>(m: &Mutex<Point>, f: (&mut Point) => R): R { return m.with(f); }
function visitors(): void {
    const m = Mutex.new(Point { x: 1, name: String.from("n") });
    println(m.with(nameOf)); //! the result refers to a value that can change after this call
    println(m.with((p) => p.name.asStr())); //! the result refers to a value that can change after this call
    println(pass(&m, (p) => p.name.asStr())); //! the result refers to a value that can change after this call
    const f = (p: &mut Point): &i32 => &p.x; println(m.with(f)); //! the result refers to a value that can change after this call
    const c = Cell.new([1].toVector()); println(c.update((v) => v.iterate()).count()); //! the result refers to a value that can change after this call
    println(c.update((v) => (1, v.at(0))).0);  //! the result refers to a value that can change after this call
    const l = ReadWriteLock.new(String.from("s")); println(l.read((v) => v.asStr())); //! the result refers to a value that can change after this call
}
