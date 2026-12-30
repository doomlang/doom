---
title: Features
description: Ownership without lifetimes, enums and pattern matching, compile-time code, async, SIMD, graphics cards, C headers, and one tool for everything.
path: /features
order: 2
---

# Features

## Memory without a garbage collector

Every value has one owner and is freed when the owner ends. References are
checked while compiling, and their lifetimes are inferred.

```typescript
struct Player { name: String; score: i32; }

function best(players: []Player): &Player | null {
    let found = players.first();
    for (const player of players) {
        if (found == null || player.score > found!.score) { found = player; }
    }
    return found;
}

function main(): void {
    const players = [
        Player { name: String.from("Ada"), score: 7 },
        Player { name: String.from("Grace"), score: 9 },
    ];
    println(best(&players)!.name);
}
```

`best` returns a reference into the list, not a copy. The compiler makes sure
that the list lives long enough, without a single annotation.

## Enums with data, and matching that covers every case

```typescript
enum Event {
    Quit,
    Key(code: u32),
    Move(x: i32, y: i32),
}

function describe(event: &Event): String {
    return match (event) {
        Quit => String.from("bye"),
        Key(code) if (*code == 27) => String.from("escape"),
        Key(code) => `key ${code}`,
        Move(x, y) => `to ${x}, ${y}`,
    };
}

function main(): void { println(describe(&Event.Move(3, 4))); }
```

Add a case, and the compiler shows every place that has to handle it.

## Errors are values

`Result<T, E>` holds a value or an error, and `?` passes the error on.
`T | null` holds a value or nothing. Neither can be ignored by accident.

## Threads without data races

```typescript
import { parallelMap } from "std/thread";

function isPrime(value: u32): bool {
    let by: u32 = 2;
    while (by * by <= value) {
        if (value % by == 0) { return false; }
        by += 1;
    }
    return value > 1;
}

function main(): void {
    const numbers = (0 as u32..100000).collect();
    const answers = parallelMap(&numbers, (value) => isPrime(*value));
    println(answers.asSlice().filter((prime) => *prime).length);
}
```

Only values that are safe to share can reach another thread. Forgetting a
lock is an error of the compiler, not a surprise in production.

## Graphics cards without another language

```typescript
kernel mandelbrot(index: usize, out: []mut u32, width: usize): void {
    const x = (index % width) as f32 / width as f32 * 3.0 - 2.0;
    const y = (index / width) as f32 / width as f32 * 3.0 - 1.5;
    let (a, b): (f32, f32) = (0.0, 0.0);
    while (out[index] < 1000 && a * a + b * b < 4.0) {
        (a, b) = (a * a - b * b + x, 2.0 * a * b + y);
        out[index] += 1;
    }
}

function main(): void {
    let out = Vector<u32>.new();
    out.resize(1024 * 1024, 0);
    mandelbrot.dispatch(out.length, &mut out, 1024);
    println(out[600 * 1024 + 300]);
}
```

A `kernel` is an ordinary function that is called for every index. Threads
start with the work, and the graphics card takes over when it is faster. An
index out of bounds stops the program there too, with the line where it
happened.

## Compile-time code is ordinary code

```typescript
function squares(): [u32; 8] {
    let out: [u32; 8] = [0; 8];
    for (const i of 0..8) { out[i] = (i * i) as u32; }
    return out;
}

const SQUARES = comptime { squares() };

function main(): void { println(SQUARES[7]); }
```

There is no second language for macros. Reflection over fields and derived
methods use the same mechanism.

## C without bindings

```typescript
import c "math.h";

function main(): void { println(unsafe { c.hypot(3.0, 4.0) }); }
```

Import a header and call it. DOOM code can also become a static or shared
library with a generated header.

## And also

- `async` functions as state machines. Programs that do not use them carry no
  runtime for them
- Portable SIMD vectors: `simd<f32, 8>`
- Overflow and index checks in debug and release builds
- Linux, macOS, Windows, WebAssembly, and programs without an operating
  system
- A formatter, tests, documentation, packages, and a language server in one
  program
