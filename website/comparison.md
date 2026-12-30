---
title: Comparison
description: How DOOM differs from C, C++, Rust, Zig, Go, and TypeScript.
path: /comparison
order: 10
---

# Next to other languages

All of these languages are older, have larger communities, and more libraries.
If you need something for production today, take one of them.

| | DOOM | C | Rust | Zig | Go | TypeScript |
|---|---|---|---|---|---|---|
| Frees memory | when the owner ends | by hand | when the owner ends | by hand | garbage collector | garbage collector |
| Use after free is | an error while compiling | undefined | an error while compiling | undefined, or found by an allocator | impossible | impossible |
| Data races are | an error while compiling | undefined | an error while compiling | undefined | found by a tool | impossible without shared buffers |
| Overflow of integers | stops the program | undefined for signed ones | stops debug builds, wraps in release builds | stops debug and safe builds | wraps | numbers are floating point |
| Lifetimes | inferred | in your head | sometimes written | in your head | none | none |
| Runs C headers | imports them | is C | with a generator | imports them | with cgo | no |
| Compile-time code | ordinary functions | macros | constant functions and macros | ordinary functions | no | no |

## Coming from TypeScript

The syntax will feel like home. New are types with sizes, no `any`, no
exceptions, and the question who owns a value. There are no classes and no
optional parameters.

## Coming from Rust

Ownership works the same way, but lifetimes are never written and interfaces
take the place of traits. The price is that the compiler looks into functions
to learn what they return, and that a few programs which need written
lifetimes cannot be expressed. The library is much smaller.

## Coming from Go

Programs start as fast and are smaller. There is no garbage collector, errors
cannot be ignored, and generic code is compiled for each type. `async` and
threads take the place of goroutines.

## Coming from C or C++

You keep control of memory and layout, and can call your C code directly.
Checks of indexes and overflow stay on, which [costs a
little](performance.md). There is one build tool instead of many.
