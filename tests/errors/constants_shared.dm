// Safe code can use constants from every thread.
import { Cell, Rc } from "std/box";
import { Mutex } from "std/sync";

struct Holder { shared: &Rc<i32>; }
struct Handler { name: str; run: (i32) => i32; }

const COUNT = Cell.new(1); //! every thread can use a constant, but Cell<i32> is not ThreadSafe
const HOLDER = Holder { shared: &Rc.new(1) }; //! every thread can use a constant, but Rc<i32> is not ThreadSafe
const LOCKED = Mutex.new(1);
const HANDLERS: []Handler = &[Handler { name: "same", run: (n) => n }];

function main(): void {
    println(COUNT.get() + *HOLDER.shared.get() + (HANDLERS[0].run)(1));
    const _ = LOCKED.lock();
}
