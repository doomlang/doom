# The DOOM language guide

This guide shows the language as the compiler implements it today. The
examples are complete files, and the test suite compiles every one of them.
The [specification](../DOOM_LANGUAGE_SPEC.md) describes the goals of the
language, and the [standard library reference](std.md) lists every module.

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
- [Vectors of numbers](#vectors-of-numbers)
- [Calling C](#calling-c)
- [Tests](#tests)

## Programs

A program starts at `main`. Run a file with `doom run hello.dm`.

```typescript
function main(): void {
    const name = "DOOM";
    println(`Hello from ${name}!`);
}
```

Statements end with a semicolon and blocks always have braces. `main` returns
`void`, an `i32` exit status, or a `Result`, whose error is printed and ends
the program with status 1. A failed check, such as an index out of bounds,
prints its location and ends the program with status 101.

## Values and types

`const` introduces a name that never changes and `let` one that can.
Types are inferred from the value or written after a colon.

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

A variable can get its value later. The compiler checks that this happens
before it is used. An assignment to a tuple changes several variables at once.

```typescript
function main(): void {
    let size: str;
    if (sizeOf<usize>() == 8) { size = "64"; } else { size = "32"; }
    let (low, high) = (9, 4);
    if (low > high) { (low, high) = (high, low); }
    println(`${size} bits, ${low} to ${high}`);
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

Numbers never convert on their own. `as` converts explicitly and checks that
an integer fits. `truncate` keeps the low bits instead. Arithmetic is checked
in every build. The `wrapping` methods opt out of it.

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

Conditions are always `bool`. `if`, `while`, and `for` work as in TypeScript.
`a..b` excludes `b` and `a..=b` includes it. A label names an outer loop.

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

Ranges are iterators outside of `for`, such as in `(0..10).reverse()` or
`(1..=5).map((n) => n * n)`.

`match` picks the first pattern that fits and must cover every case. A guard
follows the pattern in parentheses. The name of a constant compares with its
value, and any other name is a new variable for the value.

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

`defer` runs a block when the surrounding scope ends.

```typescript
function main(): void {
    defer { println("last"); }
    println("first");
}
```

## Functions and closures

Parameters and results have written types. Arrow functions can leave them out
when the surrounding code decides them.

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

A plain closure borrows what it uses and cannot outlive it. A `move` closure
owns its captures, so it can be returned or stored. Its type is written
`move (i32) => i32`.

## Structs and enums

Structs hold fields, and enums hold one of several cases that can have
fields. Both can have methods. A function without `self` is called on the
type.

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

The compiler writes the methods of `Clone`, `Display`, `Equal`, `Ordered`,
and `Hashable` for a type that declares them without a body. `ToJson` and
`FromJson` from `std/json` work the same way:

```typescript
import { FromJson, Json, ToJson } from "std/json";

struct Settings implements FromJson, ToJson {
    name: String;
    retries: u32 | null;
}

function main(): Result<void, String> {
    const settings = Json.parse("{\"name\": \"demo\"}")?.decode<Settings>()?;
    println(settings.toJson());
    return Ok();
}
```

Types with `Equal` and `Hashable` can be keys of a `Map`, which remembers the
order of insertion:

```typescript
import { Map } from "std/map";

function main(): void {
    let counts = Map<str, i32>.new();
    for (const word of "to be or not to be".split(" ")) { *counts.getOrSet(word, 0) += 1; }
    println(counts);
}
```

## Missing values and errors

There is no null pointer. `T | null` is a different type than `T`, and the
compiler asks for a check before the value is used.

- `value ?? other` replaces a missing value.
- `value!` takes the value and stops the program when it is missing.
- A comparison with `null` narrows a `const` in the code that follows.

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

Functions that can fail return a `Result<T, E>`. `?` returns the error to the
caller, and so there are no exceptions.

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

In a function whose error is a `String`, `?` turns any other error that can be
printed into its text, so `mapErr` is only needed to say more.

## Ownership

Every value has one owner and is destroyed when its owner goes out of scope.
There is no garbage collector. Passing or assigning a value that owns
something moves it, and the old name can no longer be used.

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

References follow two rules that the compiler checks:

1. A value has either any number of shared references or one exclusive
   reference at a time.
2. A reference never outlives the value it points to.

Lifetimes are inferred, including those between the parameters and the result
of a function, so there is no syntax for them. A borrow ends after its last
use. Numbers, `bool`, `str`, shared references, and other small values
without resources are copied instead of moved.

Functions that take `&T` for any type, such as `println`, borrow what you pass
on their own. Others show it at the call: `area(&square)`.

A type can release a resource with a `drop` method.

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

This prints `working`, `closing second`, and `closing first`. When one owner
is not enough, `std/box` has `Rc` for shared ownership on one thread and
`Cell` for changes behind a shared reference, and `std/sync` has `Arc` and
`Mutex` for several threads.

Raw pointers and calls into C need an `unsafe` block, which does not turn off
any other check.

```typescript
function main(): void {
    let value = 1;
    const pointer = &mut value as *mut i32;
    unsafe { *pointer += 1; }
    println(value);
}
```

A failure inside a function marked with `@caller` is reported where the
function was called, which helps with functions that check their arguments.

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

An interface lists methods and can provide some of them. Types name the
interfaces they implement. `extend` adds methods or an interface to a type
from elsewhere.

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

Generic code is compiled once for each type it is used with. `&dyn Animal`
chooses the method while the program runs, and `Owned<dyn Animal>` from
`std/box` owns such a value.

## Text and collections

`str` is a view of UTF-8 text and `String` owns and grows it. Template
literals build a `String` from any value that implements `Display`.
`Vector`, `Map`, and `String` need no import.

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

`for (const item of values)` visits references to the elements of an array,
slice, or `Vector`. `values.intoIterator()` takes the elements out instead, and
`for (let item of ...)` gives a variable that can change.

## Modules

Every file is a module. `export` makes a declaration visible to others.

```typescript
import * as path from "std/path";
import { Duration, sleep } from "std/time";

export const LIMIT = 10;

export function extension(file: str): str {
    sleep(Duration.fromMilliseconds(1));
    return path.extension(file);
}
```

`"./shapes.dm"` is a file next to the importing one, `"std/..."` is the
standard library, and `"pkg/..."` is a dependency. See
[packages](packages.md).

## Compile time

`comptime` runs ordinary code while compiling. It has no access to files, the
network, or the clock, and stops after a fixed number of steps.

```typescript
function squares(): [u32; 8] {
    let out: [u32; 8] = [0; 8];
    for (const i of 0..8) { out[i] = (i * i) as u32; }
    return out;
}

comptime const SQUARES: [u32; 8] = comptime { squares() };

function main(): void { println(SQUARES[7]); }
```

## Threads

The type system prevents data races. Only values that are `ThreadSafe` can
move to another thread, which the compiler derives from their parts.

```typescript
import { Arc, Mutex } from "std/sync";
import { parallelMap, Thread } from "std/thread";

function main(): void {
    const total = Arc.new(Mutex.new(0));
    let threads = Vector<Thread<void>>.new();
    for (const i of 1..=4) {
        const shared = total.share();
        threads.push(Thread.start(move () => shared.get().with((sum) => { *sum += i; })).expect("thread"));
    }
    for (const thread of threads.asMutSlice()) { thread.join(); }
    println(*total.get().lock().get());
    println(parallelMap([1, 2, 3], (value) => *value * 10));
}
```

## Async functions

An `async` function returns a `Future`, which does nothing until something
awaits it. `std/async` runs futures on one thread and has timers, sockets,
and tasks. Programs that do not use it carry no runtime for it.

```typescript
import { both, run, sleep } from "std/async";
import { Duration } from "std/time";

async function later(value: i32): i32 {
    await sleep(Duration.fromMilliseconds(10));
    return value;
}

async function sum(): i32 {
    const (left, right) = await both(later(1), later(2));
    return left + right;
}

function main(): void { println(run(sum())); }
```

## Vectors of numbers

`simd<T, N>` holds 2 to 64 lanes. Operators work on every lane at once and
compile to vector instructions where the target has them.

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

A `kernel` is a function that is called once for every index below a count.
`dispatch` makes all calls at the same time, with threads and with the
graphics card if that is faster:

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

The parameters after the index are numbers, structs of numbers, and slices of
them. A kernel can call other functions, but it cannot use the heap, text,
closures, or recursion. Checks work as everywhere: an index out of bounds
stops the program.

The calls run in any order. Two of them should only change the same element
through `Atomic<u32>` or `Atomic<i32>` of `std/sync`. The compiler does not
check this.

Graphics cards can round functions such as `sin` differently in the last
digit. Start a program with `DOOM_GPU=off` to only use threads, or with
`DOOM_GPU=require` to only use the card and learn why if it cannot.
`graphicsCard()` of `std/gpu` returns its name.

## Calling C

Import a header and use its functions, types, and constants. The compiler
reads it with Clang.

```typescript
import c "math.h";

function main(): void { println(unsafe { c.hypot(3.0, 4.0) }); }
```

Functions and variables can also be declared by hand, and `export extern "C"` makes a
function available to C. `doom build library.dm --emit header` writes the
header for it, and `--emit lib` or `--emit shared` the library.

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

See [examples/sqlite.dm](../examples/sqlite.dm) for a safe wrapper around a C
library.

## Tests

`test` blocks live next to the code they test. `doom test` runs them.

```typescript
function double(value: i32): i32 { return value * 2; }

test "doubling" {
    assert(double(4) == 8);
    assert(double(-1) == -2, "negative numbers");
}
```
