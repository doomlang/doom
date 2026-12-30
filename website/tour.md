---
title: The tour
description: DOOM in ten minutes for people who know TypeScript, Rust, Go, or C.
path: /tour
order: 4
---

# DOOM in ten minutes

## Variables and types

```typescript
function main(): void {
    const name = "Ada";        // cannot change
    let count = 3;             // can change
    count += 1;
    const large: i64 = 5000000000;
    const half = 0.5;          // f64
    println(`${name} ${count} ${large} ${half}`);
}
```

Integers have a size in their name: `i32`, `u8`, `usize`. They never convert
on their own. Write `count as i64` when you mean it, and the program stops
when the value does not fit.

## Functions and arrow functions

```typescript
function apply(items: []i32, change: (i32) => i32): Vector<i32> {
    return items.map((item) => change(*item));
}

function main(): void {
    println(apply([1, 2, 3], (n) => n * n));
}
```

`[]i32` is a view of numbers that someone else owns. `Vector<i32>` owns its
numbers and can grow.

## Text

```typescript
function main(): void {
    const line = "  apple, pear,plum ";
    const fruits = line.split(",").map((item) => item.trim()).collect();
    println(fruits.asSlice().join(" and "));
}
```

`str` is a view of text and `String` owns it. Template literals make a
`String`.

## Structs, methods, and interfaces

```typescript
interface Shape {
    function area(self: &Self): f64;
    function describe(self: &Self): String { return `area ${self.area()}`; }
}

struct Square implements Shape {
    side: f64;
    function area(self: &Square): f64 { return self.side * self.side; }
}

function main(): void {
    const shapes: []&dyn Shape = [&Square { side: 2.0 }, &Square { side: 3.0 }];
    for (const shape of shapes) { println(shape.describe()); }
}
```

There are no classes and no inheritance.

## Something or nothing

```typescript
function find(names: []str, prefix: str): str | null {
    for (const name of names) { if (name.startsWith(prefix)) { return *name; } }
    return null;
}

function main(): void {
    println(find(["Ada", "Grace"], "G") ?? "nobody");
}
```

The compiler does not let you use a value that may be null before you check.

## Errors

```typescript
function sum(text: str): Result<i32, String> {
    let total = 0;
    for (const part of text.split("+")) {
        total += part.trim().parseI32().okOr(`"${part}" is not a number`)?;
    }
    return Ok(total);
}

function main(): void {
    match (sum("1 + 2 + x")) {
        Ok(total) => println(total),
        Err(problem) => println(problem),
    }
}
```

## Owning and borrowing

```typescript
function shout(text: &mut String): void { text.push("!"); }
function measure(text: str): usize { return text.length; }

function main(): void {
    let word = String.from("hey");
    shout(&mut word);          // lend it for a change
    println(measure(&word));   // lend it for a look
    const moved = word;        // give it away
    println(moved);            // `word` cannot be used any more
}
```

A value has one owner. Others can look at it with `&`, or change it with
`&mut` while nobody else looks. That is the whole rule, and it is the reason
why there is no garbage collector.

## Threads

```typescript
import { channel } from "std/sync";
import { Thread } from "std/thread";

function main(): void {
    const (sender, receiver) = channel<i32>();
    let worker = Thread.start(move () => {
        for (const n of 1..=3) { sender.send(n * n).expect("nobody listens"); }
    }).expect("thread");
    for (const value of receiver) { println(value); }
    worker.join();
}
```

## Where to go from here

The [guide](../docs/guide.md) covers modules, generics, compile-time code,
async functions, SIMD, and C.
