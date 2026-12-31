// Closures and methods behind `dyn` follow the rules of borrowing too.
import { Thread } from "std/thread";

interface Runner { function run(self: &mut Self, value: &i32): void; }

struct Background {}

extend Background implements Runner {
    function run(self: &mut Background, value: &i32): void { const _ = Thread.start(move () => { println(value); }); }
}

struct Keeper { values: Vector<&i32>; }

extend Keeper implements Runner {
    function run(self: &mut Keeper, value: &i32): void { self.values.push(value); }
}

interface Reader { function read(self: &mut Self, value: &i32): void; }

struct Counter { count: i32; }

extend Counter implements Reader {
    function read(self: &mut Counter, value: &i32): void { self.count += *value; }
}

function escapes(): void {
    const local = 1; //! 'local' cannot be changed
    let background = Background {};
    const runner: &mut dyn Runner = &mut background;
    runner.run(&local); //! 'local' does not live long enough
}

function start(text: str): void { const _ = Thread.start(move () => { println(text); }); }

function pass(use: (str) => void): void {
    const text = "a".toString(); //! 'text' cannot be changed
    use(&text); //! 'text' does not live long enough
}

function captured(): void {
    const local = 1; //! 'local' cannot be changed
    const shared = &local; //! 'local' does not live long enough
    const later = (): void => { const _ = Thread.start(move () => { println(shared); }); };
    later();
}

function kept(): void {
    let list = Vector<&i32>.new();
    {
        const inner = 5;
        const add = (): void => { list.push(&inner); }; //! 'inner' does not live long enough
        add();
    }
    println(list);
}

function chosen(): void {
    const outer = 1;
    let best = &outer;
    {
        const inner = 5;
        const choose = (): void => { best = &inner; }; //! 'inner' does not live long enough
        choose();
    }
    println(best);
}

function received(): void {
    let list = Vector<&i32>.new();
    const add = (value: &i32): void => { list.push(value); }; //! a closure cannot keep a reference that it receives as an argument
    add(&1);
    println(list);
}

function changed(): void {
    let list = Vector.from([1]);
    const grow = (): void => {
        const first = &list[0];
        list.push(2); //! a captured value cannot be changed
        println(first);
    };
    grow();
}

function returned(): void {
    let list = Vector.from([1]);
    const access = (): &mut Vector<i32> => &mut list; //! a closure cannot return a reference to a captured variable that it changes
    const first = &access()[0];
    access().push(2);
    println(first);
}

// Nothing behind `Reader` keeps what it receives.
function fine(): void {
    let counter = Counter { count: 0 };
    let world = 1;
    {
        const reader: &mut dyn Reader = &mut counter;
        for (const _ of 0..2) {
            reader.read(&world);
            world += 1;
        }
    }
    let items = Vector.from([1, 2, 3]);
    let iterator = items.iterate();
    const next = (): (&i32) | null => iterator.next();
    const (a, b) = (next(), next());
    println(`${a} ${b} ${counter.count}`);
    pass(start);
}

function main(): void { fine(); }
