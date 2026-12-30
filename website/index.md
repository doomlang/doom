---
title: DOOM, a fast systems language that reads like TypeScript
description: DOOM compiles to small native programs, frees memory without a garbage collector, and catches memory errors and data races before the program runs.
path: /
order: 1
---

# Systems programming that reads like TypeScript

DOOM compiles to small native programs. It frees memory without a garbage
collector, and finds memory errors and data races before the program runs.

[Get started](getting-started.md) · [Take the tour](tour.md)

```typescript
import { readText } from "std/fs";
import { IoError } from "std/os";

function main(): Result<void, IoError> {
    const text = readText("README.md")?;
    let counts = Map<str, i32>.new();
    for (const word of text.words()) {
        const count = counts.get(word).map((n) => *n) ?? 0;
        counts.set(word, count + 1);
    }
    for (const (word, count) of &counts) {
        if (*count > 5) { println(`${word}: ${count}`); }
    }
    return Ok();
}
```

## Familiar

Functions, template literals, arrow functions, `import`, and `interface` work
the way you expect. What is new are types for exact sizes and a compiler that
knows who owns a value.

## Safe

There is no null pointer, no use after free, no unchecked index, and no data
race in safe code. You never write a lifetime. [How it works](safety.md)

## Fast

Optimized programs come from the same Clang or GCC that compiles C. The
compiler answers in milliseconds, because an answer you wait for is an
answer you stop asking for. [Benchmarks](performance.md)

## Made for people and for AI agents

An agent can run a piece of code, test it, and read documentation that fits
the installed version, all without leaving the machine.
[Working with agents](ai-agents.md)

## Everything in one command

`doom` builds, tests, formats, documents, manages packages, and serves
editors. A C compiler is the only thing it needs.

## Young, and honest about it

DOOM is at version 0.3. The language can still change. The compiler is written
in DOOM and builds itself, and [the status page](../STATUS.md) lists what is
tested and what is missing.
