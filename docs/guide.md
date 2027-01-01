# The DOOM language guide

This guide takes you through the whole language. It assumes that you have
programmed before. If you know TypeScript, much will look familiar, and the
chapter on [ownership](#ownership) is the one to take your time with.

Every example is a complete program. Save it as `hello.dm` and start it with
`doom run hello.dm`. When you need an exact rule, look in the
[specification](spec.md). The [reference](std.md) lists every function of the
standard library.

- [Programs](#programs)
- [Values and types](#values-and-types)
- [Control flow](#control-flow)
- [Functions and closures](#functions-and-closures)
- [Structs and enums](#structs-and-enums)
- [Missing values and errors](#missing-values-and-errors)
- [Ownership](#ownership)
- [Interfaces and generics](#interfaces-and-generics)
- [Text and collections](#text-and-collections)
- [Modules](#modules)
- [Compile time](#compile-time)
- [Threads](#threads)
- [Async functions](#async-functions)
- [Web applications](#web-applications)
- [Vectors of numbers](#vectors-of-numbers)
- [Kernels](#kernels)
- [Calling C](#calling-c)
- [Tests](#tests)

## Programs

A program starts at `main`:

```typescript
function main(): void {
    const name = "DOOM";
    println(`Hello from ${name}!`);
}
```

Statements end with a semicolon, and blocks always have braces.

`main` can also return an `i32`, which becomes the exit status, or a `Result`. If
that is an error, it is printed and the status is 1.

When something goes wrong that the program does not handle, such as an index out
of bounds, it stops and prints the file and line. This is called a panic, and the
status is 101.

## Values and types

Use `const` for a value that stays the same and `let` for one that changes. The
compiler finds out the type, or you write it after a colon.

```typescript
function main(): void {
    const answer = 42;               // i32
    const ratio = 0.5;               // f64
    const large: u64 = 1 << 40;
    let count: usize = 0;
    count += 1;
    const letter = 'a';              // u8
    const point = (3, "three");      // a tuple
    const numbers = [1, 2, 3];       // [i32; 3]
    const zeros: [u8; 64] = [0; 64];
    const middle: []i32 = numbers[1..];
    println(`${answer} ${ratio} ${large} ${count} ${letter} ${point.1} ${zeros.length} ${middle}`);
}
```

You can give a variable its value later. The compiler makes sure that it has one
before you use it. With a tuple you can change several variables at once.

```typescript
function main(): void {
    let size: str;
    if (sizeOf<usize>() == 8) { size = "64"; } else { size = "32"; }
    let (low, high) = (9, 4);
    if (low > high) { (low, high) = (high, low); }
    println(`${size} bits, ${low} to ${high}`);
}
```

Its type can wait too. An empty list gets it from what you put in, and a variable that
starts with `null` from its first value:

```typescript
function main(): void {
    let words = Vector.new();
    let longest = null;
    for (const word of "a list of words".words()) {
        words.push(word);
        if (longest == null || word.length > longest!) { longest = word.length; }
    }
    println(`${words.length} words, at most ${longest!} letters`);
}
```

| Types | |
|---|---|
| `i8` `i16` `i32` `i64` `i128` `isize` | signed integers |
| `u8` `u16` `u32` `u64` `u128` `usize` | unsigned integers |
| `f32` `f64` | floating point numbers |
| `bool` `void` | truth values and nothing |
| `str` `String` | borrowed and owned UTF-8 text |
| `[T; N]` `[]T` `[]mut T` | arrays and views of elements |
| `(A, B)` | tuples |
| `&T` `&mut T` | shared and exclusive references |
| `*const T` `*mut T` | raw pointers |
| `T \| null` | a value that may be missing |
| `simd<T, N>` | vectors of numbers |

Numbers never convert on their own. Use `as` to convert one, which stops the
program if the value does not fit. `truncate` cuts off the upper bits instead.

Arithmetic is checked too: if a sum is too large for its type, the program stops
instead of going on with a wrong number. This is also true in release builds.
When you want numbers to wrap around, use methods such as `wrappingAdd`. `i32.MAX` and
`i32.MIN` are the limits of a type.

```typescript
function main(): void {
    const total: i32 = 300;
    const wide = total as i64;
    const low = truncate<u8>(total);         // 44
    const wrapped = (250 as u8).wrappingAdd(10);  // 4
    println(`${wide} ${low} ${wrapped} ${(2.9 as i32)}`);
}
```

## Control flow

`if`, `while`, and `for` work as in TypeScript, but conditions must be a `bool`.
`0..3` counts 0, 1, 2, and `1..=3` includes the 3. Give a loop a label to leave it
from an inner one.

```typescript
function main(): void {
    for (const i of 0..3) { print(`${i} `); }
    for (let i = 10; i > 0; i -= 5) { print(`${i} `); }
    outer: for (const row of 1..=3) {
        for (const column of 1..=3) {
            if (row * column == 6) {
                println(`${row} times ${column}`);
                break outer;
            }
        }
    }
    const size = 7;
    println(size > 5 ? "large" : "small");
}
```

Ranges are also useful outside of loops, for example `(0..10).reverse()` or
`(1..=5).map((n) => n * n)`.

`match` picks the first pattern that fits. If you forget a case, the program does
not compile. You can add a condition with `if`. A new name in a pattern holds the
value, and the name of a constant compares with it.

```typescript
function describe(value: i32): str {
    return match (value) {
        0 => "zero",
        1 | 2 | 3 => "a few",
        other if (other < 0) => "negative",
        _ => "many",
    };
}

function main(): void {
    println(describe(2));
    println(describe(-8));
}
```

If only one case matters, ask with `is`. The names in the pattern are there wherever it
matched, also after an `if` that leaves:

```typescript
function main(): void {
    let waiting = Vector.from(["tea", "bread"]);
    while (waiting.pop() is Some(item)) { println(item); }

    const letter = 'k';
    if (letter is 'a'..='z' | 'A'..='Z') { println("a letter"); }

    if (!("42".parseI32() is Some(number))) { return; }
    println(number + 1);
}
```

An iterator can give some of its items to one part of a program and the rest to another.
Borrow it with `&mut` for that, or it is used up:

```typescript
function main(): void {
    let lines = "name: tea\nprice: 3\n\nVery good.\nHot.".lines();
    const head = (&mut lines).takeWhile((line) => *line != "").count();
    let body = String.new();
    for (const line of lines) { body += `${line} `; }
    println(`${head} fields, then ${body}`);
}
```

Like `match`, this moves a value if the pattern names a part of it. Write `&value is ...`
to keep it.

Patterns also look into lists. `..` stands for the elements in between, and `..names`
gives them a name:

```typescript
function run(args: []str): void {
    match (args) {
        [] | ["help"] => println("try 'add NAME...'"),
        ["add", ..names] => println(`adding ${names.length}`),
        [other, ..] => println(`unknown command ${other}`),
    }
}

function main(): void {
    run(["add", "tea", "bread"]);
    run(["sing"]);
}
```

`defer` runs a block at the end of the surrounding one, however it ends.

```typescript
function main(): void {
    defer { println("last"); }
    println("first");
}
```

## Functions and closures

Functions declare the types of their parameters and their result. Arrow functions
can leave them out when they are clear from the context.

```typescript
function apply(values: []i32, change: (i32) => i32): Vector<i32> {
    let out = Vector<i32>.new();
    for (const value of values) { out.push(change(*value)); }
    return out;
}

function adder(amount: i32): move (i32) => i32 {
    return move (value) => value + amount;
}

function main(): void {
    const offset = 10;
    println(apply([1, 2, 3], (value) => value + offset));
    println(apply([1, 2, 3], adder(100)));
}
```

The last parameters can have default values, which calls can leave out:

```typescript
function join(parts: []str, separator: str = ", "): String {
    return parts.join(separator);
}

function main(): void {
    println(join(["a", "b"]));          // a, b
    println(join(["a", "b"], "-"));     // a-b
}
```

An arrow function can use variables around it, like `offset` above. It only
borrows them, so it cannot live longer than they do. Write `move` to give the
variables to the function. Then you can return or store it, and its type is
`move (i32) => i32`.

Such a function can be called many times, so it has to keep what it owns. If yours only
needs one call, take a `once () => void` instead. Then a closure with `move` can pass its
values on, and one without still borrows:

```typescript
function measure(name: str, work: once () => usize): void {
    println(`${name}: ${work()}`);
}

function store(text: String): usize { return text.length; }

function main(): void {
    const text = "hello".toString();
    measure("length", () => text.length);
    measure("bytes", move () => store(text));
}
```

`option.map`, `cell.update`, and `mutex.with` take such functions, too. To keep one for
later or to send it to a thread, write `move once () => void`.

## Structs and enums

A struct groups fields. An enum is one of several cases, and each case can carry
values of its own. Both can have methods. A function without `self` is called on
the type, like `Point.origin()`.

```typescript
struct Point implements Clone, Display, Equal {
    x: f64;
    y: f64;

    function origin(): Point { return Point { x: 0.0, y: 0.0 }; }

    function distance(self: &Point, other: &Point): f64 {
        const x = self.x - other.x;
        const y = self.y - other.y;
        return (x * x + y * y).sqrt();
    }

    function move(self: &mut Point, x: f64, y: f64): void {
        self.x += x;
        self.y += y;
    }
}

enum Message {
    Quit,
    Text(content: String),
    Resize(width: u32, height: u32),
}

function show(message: &Message): String {
    return match (message) {
        Quit => String.from("quit"),
        Text(content) => content.clone(),
        Resize(width, height) => `${width} by ${height}`,
    };
}

function main(): void {
    let point = Point.origin();
    point.move(3.0, 4.0);
    println(point.distance(&Point.origin()));
    println(show(&Message.Resize(80, 24)));
    println(show(&Message.Text(String.from("hi"))));
    println(show(&Message.Quit));
    println(point);
}
```

`&Message.Quit` can also be `&Quit`, because `show` expects a `Message`. You need the name
of the enum only where nothing says which one you mean.

`Point` has no method for printing or comparing, but the last line prints it. The
compiler writes such methods when you list `Clone`, `Display`, `Equal`, `Ordered`,
or `Hashable` after `implements`. `ToJson` and `FromJson` from `std/json` work the
same way:

```typescript
import { FromJson, parseJson, ToJson } from "std/json";

struct Settings implements FromJson, ToJson {
    name: String;
    retries: u32 | null;
}

function main(): Result<void, String> {
    const settings = parseJson<Settings>("{\"name\": \"demo\"}")?;
    println(settings.toJson());
}
```

Types with `Equal` and `Hashable` can be the keys of a `Map`. A map remembers the
order in which you added its entries:

```typescript
import { Map } from "std/map";

function main(): void {
    let counts = Map<str, i32>.new();
    for (const word of "to be or not to be".split(" ")) { *counts.getOrSet(word, 0) += 1; }
    println(counts);
}
```

Brackets read and change entries too. `ages["Eve"]` stops the program if there is no
such key, while `ages.get("Eve")` gives you `null`:

```typescript
import { Map } from "std/map";

function main(): void {
    let ages = Map<str, i32>.new();
    ages["Eve"] = 34;
    ages["Eve"] += 1;
    println(ages["Eve"]);                   // 35
    println(ages.get("Adam") ?? 0);         // 0
}
```

If you only need some fields of a struct, take it apart. This works for variables, in
loops, and in a `match`, where you can also compare fields:

```typescript
struct Point { x: i32; y: i32; }

function place(point: &Point): String {
    return match (point) {
        { x: 0, y: 0 } => "in the middle".toString(),
        { x: 0, y } => `${y} up`,
        { x, y: height } => `${x} to the side, ${height} up`,
    };
}

function main(): void {
    const { x, y } = Point { x: 3, y: 4 };
    println(x * y);
    for (const point of [Point { x: 0, y: 2 }, Point { x: 1, y: 5 }]) { println(place(point)); }
}
```

Arrays work in the same way: `const [first, .., last] = [1, 2, 3, 4];`. For lists of any
length, use `is` or `match`.

Fields can have default values, so that only the interesting ones have to be written.
`FromJson` uses them too if a field is missing:

```typescript
struct Settings {
    name: String;
    port: u16 = 8080;
    folders: Vector<String> = Vector.new();
}

function main(): void {
    const settings = Settings { name: "demo".toString() };
    println(`${settings.name} on port ${settings.port}, ${settings.folders.length} folders`);
}
```

To change a few fields of a value, take the others with `...`. This moves text and
lists out of the old value. Write `...settings.clone()` to keep it whole.

```typescript
struct Style implements Clone { font: String; size: i32; bold: bool; }

function main(): void {
    const text = Style { font: "Inter".toString(), size: 14, bold: false };
    const title = Style { ...text.clone(), size: 32, bold: true };
    println(`${title.font} ${title.size}, ${text.font} ${text.size}`);
}
```

## Missing values and errors

A value can only be missing if its type says so: `T | null`. The compiler makes you
check before you use it. There are several ways:

- `value ?? other` uses `other` if the value is missing. In place of `other` you can
  also leave: `value ?? return Err("missing")`, `?? break`, or `?? continue`. If there is
  more to do first, write a block: `value ?? { println("missing"); return; }`.
- `if (value != null)` lets you use a `const` as an ordinary value inside, and also a field
  such as `node.next` that nothing can change in the meantime.
- `if (find() is Some(value))` does it in one step, without a `const` before.
- `value!` stops the program if the value is missing. Use it when you are sure.

```typescript
function find(names: []str, wanted: str): usize | null {
    for (const (index, name) of names.iterate().enumerate()) {
        if (*name == wanted) { return index; }
    }
    return null;
}

function main(): void {
    const names = ["ada", "grace"];
    const found = find(names, "grace");
    if (found != null) { println(found + 1); }
    println(find(names, "alan") ?? 99);
}
```

DOOM has no exceptions. A function that can fail returns a `Result<T, E>`, which is
either `Ok` or `Err`. A `?` after a call takes the value, or returns the error to
your own caller:

```typescript
import { readText } from "std/fs";

function firstNumber(path: str): Result<i32, String> {
    const text = readText(path).mapErr((error) => `cannot read ${path}: ${error}`)?;
    for (const line of text.lines()) {
        const number = line.trim().parseI32();
        if (number != null) { return Ok(number); }
    }
    return Err(`${path} has no number`);
}

function main(): void {
    match (firstNumber("numbers.txt")) {
        Ok(number) => println(number),
        Err(problem) => println(problem),
    }
}
```

If your function returns `Result<T, String>`, `?` turns other errors into text by
itself. You only need `mapErr` to add something, like the path above. If one variant of
your own enum should hold the text, its name is enough: `.mapErr(ConfigError.Broken)`.

Text is enough to show an error. If your callers should react to it, write an enum with
one variant for each kind of error. `?` picks the variant that holds the error:

```typescript
import { Json, JsonError } from "std/json";
import { readText } from "std/fs";
import { IoError } from "std/os";

enum ConfigError {
    File(error: IoError),
    Syntax(error: JsonError),
}

function readConfig(path: str): Result<Json, ConfigError> {
    const text = readText(path)?;
    return Ok(Json.parse(&text)?);
}

function main(): void {
    match (readConfig("config.json")) {
        Ok(config) => println(config),
        Err(File(NotFound)) => println("there is no config.json"),
        Err(File(error)) => println(`cannot read config.json: ${error}`),
        Err(Syntax(error)) => println(`config.json has a mistake: ${error}`),
    }
}
```

`readText` loads a whole file. Read a large one line by line, which only keeps a small
piece in the memory. Reading can fail at any line, so each one is a `Result`:

```typescript
import { File } from "std/fs";
import { BufferedReader } from "std/io";

function countErrors(path: str): Result<i32, String> {
    let count = 0;
    for (const line of BufferedReader.new(File.open(path)?)) {
        if (line?.contains("ERROR")) { count += 1; }
    }
    return Ok(count);
}

function main(): void {
    match (countErrors("server.log")) {
        Ok(count) => println(`${count} errors`),
        Err(problem) => println(problem),
    }
}
```

The same works for a `TcpStream`, a `TlsStream`, and the output of a `Child`.

## Ownership

DOOM has no garbage collector, and you do not free memory yourself. Instead, each
value has one owner, usually a variable. When the variable goes out of scope, the
value is freed.

If you assign a value to another variable or pass it to a function, the ownership
moves there, and you can no longer use the old name. Often you only want to let a
function look at a value. Then you lend it: `&text` for reading, and `&mut text`
for changing it. If you need two independent values, use `clone`.

```typescript
function measure(text: &String): usize { return text.length; }
function grow(text: &mut String): void { text.push("!"); }
function consume(text: String): void { println(text); }

function main(): void {
    let text = String.from("hello");
    println(measure(&text));
    grow(&mut text);
    const copy = text.clone();
    consume(text);
    // measure(&text) is an error here: 'text' was moved.
    println(copy);
}
```

The compiler checks two rules for references:

1. At any time, a value has either many references that read it, or a single one
   that changes it.
2. A reference never lives longer than the value it points to.

A reference counts until the last time you use it. If you know Rust: there are no
lifetimes to write, because the compiler infers them, also across functions.

Numbers, `bool`, `str`, and other small values that own nothing are copied, so
these rules rarely matter for them. And `println` borrows what you pass without an
`&`, like all functions that accept a reference to any type.

If your type holds something that has to be released, such as a file, give it a
`drop` method. It runs when the owner goes away:

```typescript
struct Guard {
    name: str;

    function drop(self: &mut Guard): void { println(`closing ${self.name}`); }
}

function main(): void {
    const _first = Guard { name: "first" };
    const _second = Guard { name: "second" };
    println("working");
}
```

This prints `working`, `closing second`, and `closing first`.

Sometimes one owner is not enough. `Rc` from `std/box` lets several parts of a
program own a value, and `Cell` changes a value behind a shared reference. Between
threads, use `Arc` and `Mutex` from `std/sync`.

You use the value in a `Box`, `Rc`, `Arc`, or `Owned` as if it stood there itself:

```typescript
import { Rc } from "std/box";

struct Settings {
    title: String;
    size: i32;
}

function describe(settings: &Settings): String {
    return `${settings.title} at ${settings.size}`;
}

function main(): void {
    const settings = Rc.new(Settings { title: "Editor".toString(), size: 14 });
    const other = settings.share();
    println(settings.size);
    println(other.title.toUpperAscii());
    println(describe(&other));
}
```

The holder's own methods come first. When both have one with the same name, `get()`
gives you the value: `box.get().get(key)`.

Raw pointers and calls to C need an `unsafe` block. Inside it, you are responsible
for the pointers. All other checks stay on.

```typescript
function main(): void {
    let value = 1;
    const pointer = &mut value as *mut i32;
    unsafe { *pointer += 1; }
    println(value);
}
```

`std/memory` has what a container of your own needs: `allocate` and `release`, and
functions that move values in and out of memory that is not initialized. `drop` cleans
up, and the users of the type need no `unsafe`:

```typescript
import { allocate, dropInPlace, pointerAdd, pointerRead, pointerWrite, release } from "std/memory";

// Holds a fixed number of values.
struct Stack<T> {
    private data: *mut T;
    private capacity: usize;
    readonly length: usize;

    function new(capacity: usize): Stack<T> {
        return Stack { data: allocate(capacity), capacity, length: 0 };
    }

    // Gives the value back when the stack is full.
    function push(self: &mut Stack<T>, value: T): Result<void, T> {
        if (self.length == self.capacity) { return Err(value); }
        unsafe { pointerWrite(pointerAdd(self.data, self.length), value); }
        self.length += 1;
        return Ok();
    }

    function pop(self: &mut Stack<T>): T | null {
        if (self.length == 0) { return null; }
        self.length -= 1;
        return unsafe { pointerRead(pointerAdd(self.data, self.length)) };
    }

    function drop(self: &mut Stack<T>): void {
        for (const i of 0..self.length) { unsafe { dropInPlace(pointerAdd(self.data, i)); } }
        unsafe { release(self.data, self.capacity); }
    }
}

function main(): void {
    let stack = Stack<String>.new(2);
    for (const word of ["one", "two", "three"]) {
        if (stack.push(word.toString()) is Err(rest)) { println(`no room for ${rest}`); }
    }
    println(stack.pop());
}
```

This prints `no room for three` and `two`. For many small values that end together,
`Arena` from `std/arena` is ready to use.

If a function checks its arguments, an error message with the place of the call
helps more than one inside the function. Mark it with `@caller` for that:

```typescript
@caller
function tenth(items: []i32): i32 {
    assert(items.length > 9, "ten items are needed");
    return items[9];
}

function main(): void {
    println(tenth(&([1; 10] as [i32; 10])));
}
```

## Interfaces and generics

An interface lists methods that a type must have, and can already contain some of
them. A type names the interfaces it implements. With `extend` you can add methods
to a type that exists already, even to `i32`.

```typescript
interface Animal {
    function name(self: &Self): String;
    function greet(self: &Self): String { return `I am ${self.name()}`; }
}

struct Cat implements Animal {
    function name(self: &Cat): String { return String.from("a cat"); }
}

extend i32 implements Animal {
    function name(self: &i32): String { return `number ${self}`; }
}

function largest<T extends Ordered>(items: []T): &T | null {
    let best = items.first();
    for (const item of items) {
        if (best == null || item > best!) { best = item; }
    }
    return best;
}

function introduce(animals: []&dyn Animal): void {
    for (const animal of animals) { println(animal.greet()); }
}

function main(): void {
    introduce([&Cat {}, &7]);
    println(*largest([3, 9, 4])!);
}
```

`largest` works with every type that can be ordered, and the compiler creates a
fast version for each type you use. `&dyn Animal` accepts different types in one
list and finds the right method while the program runs. `Owned<dyn Animal>` from
`std/box` owns such a value.

A type parameter can also be a number. The compiler then knows sizes, so that a
multiplication of matrices that do not fit together does not compile:

```typescript
struct Matrix<const ROWS: usize, const COLUMNS: usize> {
    cells: [[f64; COLUMNS]; ROWS];

    function times<const N: usize>(self: &Self, other: &Matrix<COLUMNS, N>): Matrix<ROWS, N> {
        let result = Matrix<ROWS, N> { cells: [[0.0; N]; ROWS] };
        for (const row of 0..ROWS) {
            for (const column of 0..N) {
                for (const i of 0..COLUMNS) { result.cells[row][column] += self.cells[row][i] * other.cells[i][column]; }
            }
        }
        return result;
    }
}

function main(): void {
    const left = Matrix<1, 2> { cells: [[1.0, 2.0]] };
    const right = Matrix<2, 1> { cells: [[3.0], [4.0]] };
    println(left.times(&right).cells[0][0]);
}
```

### Operators for your own types

Types that implement `Add`, `Subtract`, `Multiply`, `Divide`, `Remainder`, or
`Negate` work with the operators. `Scale` is for a factor of another type, such as
a vector times a number:

```typescript
struct Point implements Add, Copy, Display, Scale<f64> {
    x: f64;
    y: f64;

    function add(self: &Point, other: &Point): Point { return Point { x: self.x + other.x, y: self.y + other.y }; }
    function scale(self: &Point, factor: f64): Point { return Point { x: self.x * factor, y: self.y * factor }; }
}

function sum<T extends Add & Copy>(items: []T, start: T): T {
    let total = start;
    for (const item of items) { total += *item; }
    return total;
}

function main(): void {
    const (a, b) = (Point { x: 1.0, y: 2.0 }, Point { x: 3.0, y: 4.0 });
    println(a + b * 2);
    println(sum([a, b], a).x + sum([1.5, 2.5], 0.0));
}
```

Numbers have all these interfaces, so `sum` works for them as well.

## Text and collections

There are two types for text. A `String` owns its text and can grow. A `str` is a
view of text that somebody else owns, such as a literal or a part of a `String`.
Both are UTF-8. A template like `` `${name}: ${count}` `` creates a `String`. For tables,
give values a width and numbers their decimal places: `` `${name:12} ${price:8.2}` ``. With
`<`, `>`, or `^` before the width, you choose the side, and `` `${id:05}` `` fills with zeros.
A letter at the end shows an integer in another way: `` `${address:08x}` `` in hexadecimal,
`` `${flags:b}` `` in binary, and `` `${byte:c}` `` as the character that it stands for.

`Vector` is a list that grows. `Vector`, `Map`, and `String` need no import.

```typescript
import { Set } from "std/set";

function main(): void {
    let ages = Map<String, i32>.new();
    ages.set(String.from("ada"), 36);
    ages.set(String.from("grace"), 85);
    println(ages.get("ada")!);

    const words = "the quick brown fox".split(" ").collect();
    println(words.join("-"));

    const squares = (1..6).map((n) => n * n).filter((n) => *n % 2 == 1).collect();
    println(squares);

    let seen = Set<i32>.new();
    for (const value of [1, 2, 2, 3]) { seen.add(*value); }
    println(seen.length);
}
```

A loop over a `Vector`, array, or slice gives you references, so you write `*value`
for the number itself. Use `values.intoIterator()` to take the elements out of the
vector.

## Modules

Every file is a module. Others can only use what you mark with `export`.

```typescript
import * as path from "std/path";
import { Duration, sleep } from "std/time";

export const LIMIT = 10;

export function extension(file: str): str {
    sleep(Duration.fromMilliseconds(1));
    return path.extension(file);
}
```

Paths that start with `./` or `../` are files relative to yours. `std/` is the
standard library, and `pkg/` is a [package](packages.md) that you added.

## Compile time

`comptime` runs code while your program is compiled, for example to compute a table
once instead of at every start. It is ordinary code, but it cannot reach files, the
network, or the clock.

```typescript
function squares(): [u32; 8] {
    let out: [u32; 8] = [0; 8];
    for (const i of 0..8) { out[i] = (i * i) as u32; }
    return out;
}

comptime const SQUARES: [u32; 8] = comptime { squares() };

function main(): void { println(SQUARES[7]); }
```

To put files into your program, use `std/embed`. The compiler reads them, so the
program works without them, wherever it is copied to. A path starts at the
directory of your source file.

```typescript
import { embedDirectory, embedText } from "std/embed";

const HELP = embedText("help.txt");

function main(): void {
    println(HELP);
    for (const (path, bytes) of embedDirectory("templates")) { println(`${path}: ${bytes.length} bytes`); }
}
```

## Threads

Two threads that change the same value at the same time are a compile error. To
share a value, put it into a `Mutex`, and the `Mutex` into an `Arc`. For work on a
list, `parallelMap` is often all you need.

```typescript
import { Arc, Mutex } from "std/sync";
import { parallelMap, Thread } from "std/thread";

function main(): void {
    const total = Arc.new(Mutex.new(0));
    let threads = Vector<Thread<void>>.new();
    for (const i of 1..=4) {
        const shared = total.share();
        threads.push(Thread.start(move () => shared.with((sum) => { *sum += i; })).expect("thread"));
    }
    for (const thread of threads.asMutSlice()) { thread.join(); }
    println(*total.lock());
    println(parallelMap([1, 2, 3], (value) => *value * 10));
}
```

## Async functions

Async functions suit programs that wait a lot, such as servers with many
connections. As in TypeScript, you write `async` and `await`. One difference:
calling an async function does not start it. It starts when you await it. To run
two at once, await both of them with `both`.
For a function that can fail, `await load()?` takes the value or returns the error.

`std/async` has timers, sockets, and tasks, and runs everything on one thread. `main` and
tests can await too. From other functions, start a future with `run`.

```typescript
import { both, sleep } from "std/async";
import { Duration } from "std/time";

async function later(value: i32): i32 {
    await sleep(Duration.fromMilliseconds(10));
    return value;
}

async function sum(): i32 {
    const (left, right) = await both(later(1), later(2));
    return left + right;
}

async function main(): void { println(await sum()); }
```

`spawn` starts a task that runs next to the current one, and its handle gives the result
or stops it:

```typescript
import { sleep, spawn } from "std/async";
import { Duration } from "std/time";

async function countWords(text: String): usize {
    await sleep(Duration.fromMilliseconds(10));
    return text.split(" ").count();
}

async function main(): void {
    const words = await spawn(countWords("one two three".toString()));
    const endless = await spawn(sleep(Duration.fromSeconds(1000)));
    println("both run now");
    println(await words.join());
    endless.cancel();
}
```

Code that is too short for a function of its own goes into an `async` block, which is a
future, or into an async closure. Both borrow the variables around them. What outlives the
function needs `async move` instead, and shares values through an `Arc`:

```typescript
import { AsyncListener, both, sleep } from "std/async";
import { Response, serve } from "std/http";
import { IoError } from "std/os";
import { Arc, Mutex } from "std/sync";
import { Duration } from "std/time";

async function main(): Result<void, IoError> {
    const limit = 3;
    const countdown = async {
        for (const i of 0..limit) {
            println(`${limit - i}`);
            await sleep(Duration.fromMilliseconds(200));
        }
        return "liftoff";
    };
    const double = async (value: i32) => value * 2;
    const (last, result) = await both(countdown, double(21));
    println(`${last} ${result}`);

    const visits = Arc.new(Mutex.new(0));
    await serve(AsyncListener.bind("127.0.0.1", 8080)?, async move (request) => {
        await sleep(Duration.fromMilliseconds(5));
        *visits.lock() += 1;
        return Response.text(200, `${request.path()} is visit ${*visits.lock()}`);
    })?;
}
```

Every request gets its own share of `visits`, without a call of `share`.

`for await` is a loop over things that take a while to arrive, such as the connections of
a listener, the lines of a connection, or the values of a channel. Other tasks run while it
waits. This server sends every line back:

```typescript
import { AsyncBufferedReader, AsyncListener, AsyncStream, spawn } from "std/async";
import { IoError } from "std/os";

async function echo(stream: AsyncStream): Result<void, IoError> {
    let (reader, writer) = stream.split();
    for await (const line of AsyncBufferedReader.new(reader)) {
        (await writer.writeText(`${line?}\n`))?;
    }
}

async function main(): Result<void, IoError> {
    for await (const stream of AsyncListener.bind("127.0.0.1", 7000)?) { await spawn(echo(stream?)); }
}
```

`split` lets one task read while another one writes. Between tasks, and from threads to
tasks, `channel` of `std/sync` passes values: `receiver.receiveAsync()` and
`sender.sendAsync(value)` wait without stopping the others. `every` gives a steady tick:
`for await (const _ of every(Duration.fromSeconds(1))) { ... }`.

Your own types work with `for await` if they have a method `nextAsync` that returns a
future of the next item, or of null at the end.

## Web applications

`std/http` has a client and a server, and `std/web` adds what a web application
needs. A `Router` finds the function for a request, and answers with 404 or 405 when
there is none.

```typescript
import { AsyncListener, run } from "std/async";
import { Request, Response, serve } from "std/http";
import { IoError } from "std/os";
import { escapeHtml, fileResponse, html, Parameters, Router } from "std/web";

type Handler = (&Request, &Parameters) => Response;

function hello(_: &Request, parameters: &Parameters): Response {
    return html(200, &`<h1>Hello ${escapeHtml(parameters.get("name"))}</h1>`);
}

function main(): Result<void, IoError> {
    let router = Router<Handler>.new();
    router.get("/hello/:name", hello);
    router.get("/static/*path", (request, parameters) => fileResponse(request, "public", parameters.get("path")));

    const listener = AsyncListener.bind("127.0.0.1", 8080)?;
    return run(serve(listener, move (request) => match (router.find(&request)) {
        Ok(route) => (*route.value)(&request, &route.parameters),
        Err(response) => response,
    }));
}
```

`fileResponse` only sends files below its directory, and lets browsers continue a
download or skip a file that they already have. `std/web` also reads forms, uploaded
files, and cookies. When an answer waits for something, such as a database, give `serve`
an async function or closure. The [example server](../examples/server.dm) keeps notes as JSON.

A WebSocket stays open and carries messages in both directions. Any thread can send
through a `sender`, so a chat only needs a list of them:

```typescript
import { AsyncListener, run } from "std/async";
import { serve } from "std/http";
import { IoError } from "std/os";
import { Arc, Mutex } from "std/sync";
import { AsyncWebSocket, upgradeWebSocket, WebSocketSender } from "std/websocket";

type Room = Arc<Mutex<Vector<WebSocketSender>>>;

async function chat(given: AsyncWebSocket, room: Room): void {
    let socket = given;
    room.with((members) => members.push(socket.sender()));
    while (await socket.receive() is Ok(Some(Text(text)))) {
        room.with((members) => {
            members.retain((member) => member.isOpen());
            for (const member of members.iterate()) { const _ = member.send(&text); }
        });
    }
}

function main(): Result<void, IoError> {
    const room: Room = Arc.new(Mutex.new(Vector.new()));
    const listener = AsyncListener.bind("127.0.0.1", 8080)?;
    return run(serve(listener, move (request) => {
        const own = room.share();
        return upgradeWebSocket(&request, move (socket) => chat(socket, own.share()));
    }));
}
```

`upgradeWebSocket` refuses pages of other websites, which could otherwise act in the
name of your users.

## Vectors of numbers

Processors can add or multiply several numbers with one instruction. `simd<f32, 8>`
holds eight numbers, and its operators work on all of them at once. It works on
every system, and is fast where the processor supports it.

```typescript
function dot(left: []f32, right: []f32): f32 {
    let sum = simd<f32, 8>.splat(0.0);
    let i: usize = 0;
    while (i + 8 <= left.length) {
        sum += simd<f32, 8>.load(left[i..]) * simd<f32, 8>.load(right[i..]);
        i += 8;
    }
    let total = sum.sum();
    while (i < left.length) {
        total += left[i] * right[i];
        i += 1;
    }
    return total;
}

function main(): void { println(dot([1.0; 20], [2.0; 20])); }
```

## Kernels

A `kernel` does the same small piece of work for every element of an array. You call
it with `dispatch` and the number of elements. DOOM spreads the calls over all
processor cores, or over the graphics card if that is faster:

```typescript
kernel brighten(index: usize, out: []mut f32, from: []f32, by: f32): void {
    out[index] = (from[index] * by).min(1.0);
}

function main(): void {
    const from = [0.25 as f32, 0.5, 0.75];
    let out: [f32; 3] = [0.0; 3];
    brighten.dispatch(from.length, &mut out, &from, 1.5);
    println(out[2]);
}
```

The first parameter is the index. The others can be numbers, structs of numbers,
and slices of them. A kernel can call other functions, but it cannot use the heap,
text, closures, or recursion. An index out of bounds stops the program, as
everywhere else.

The calls run in any order, so two of them should not change the same element. The
compiler does not check this. If you need it, for example to count something, use
`Atomic<u32>` or `Atomic<i32>` from `std/sync`.

Graphics cards may round functions such as `sin` differently in the last digit. For
the same result everywhere, start your program with `DOOM_GPU=off`. With
`DOOM_GPU=require` it only uses the card and tells you if it cannot.

## Calling C

You can import a C header and use what it declares. This needs Clang, even if you
build with another compiler.

```typescript
import c "math.h";

function main(): void { println(unsafe { c.hypot(3.0, 4.0) }); }
```

You can also declare functions and variables by hand. In the other direction,
`export extern "C"` makes a function available to C. Build the library with
`doom build library.dm --emit lib` or `--emit shared`, and its header with
`--emit header`.

```typescript
extern "C" {
    function abs(value: i32): i32;
    let opterr: i32;
}

@repr("C")
export struct Pair { first: i32; second: f64; }

export extern "C" function pair_sum(pair: Pair): f64 {
    return pair.first as f64 + pair.second;
}

function main(): void { println(unsafe { abs(-5) }); }
```

[examples/sqlite.dm](../examples/sqlite.dm) shows how to write a safe wrapper
around a C library.

## Tests

Write tests next to the code they test, and run them with `doom test`.

```typescript
function double(value: i32): i32 { return value * 2; }

test "doubling" {
    assert(double(4) == 8);
    assert(double(-1) == -2, "negative numbers");
}
```

A test can also expect that something panics. The text is a part of the message:

```typescript
function percent(part: u32, whole: u32): u32 { return part * 100 / whole; }

test "nothing is no whole" panics "division by zero" { percent(1, 0); }
```

`assertEqual` from `std/testing` shows both values when they differ, and `assertText`
shows the first line of two texts that differs.

## Where to go next

- [Packages](packages.md): use the work of others and publish your own
- [Commands](commands.md): everything `doom` can do
- [Examples](../examples): a web server, a wrapper for SQLite, and more
- [The standard library](std.md): or `doom docs Vector` in your terminal
