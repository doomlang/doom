---
title: Facts
description: Short texts and numbers about DOOM for posts, talks, and press.
path: /facts
---

# Facts

## In one sentence

DOOM is a systems programming language with the syntax of TypeScript, memory
safety without a garbage collector, and tools for people and AI agents in one
program.

## In one paragraph

DOOM compiles to small native programs that start in about two milliseconds.
The compiler finds memory errors and data races before a program runs, without
written lifetimes. One command builds, tests, formats, documents, and
publishes. AI agents can check a piece of code in milliseconds, get errors as
JSON with fixes, and read documentation that always matches the installed
version. The compiler is written in DOOM and open source under the MIT license.

## Numbers

| | |
|---|---|
| License | MIT |
| Compiler written in | DOOM, about 21,600 lines |
| Needs | a C compiler, such as Clang or GCC |
| Systems | Linux, macOS, Windows, WebAssembly, programs without an operating system |
| Size of the download | about 1 MB |
| Size of a program that prints one line | 54 KB |
| Start to end of that program | 2.0 ms |
| Check of a small program | 4 ms |
| Check of 252,000 lines | 198 ms |

The numbers of size and speed are from an Apple M5 with macOS 27, in December
2026. [Performance](performance.md) explains how they were measured.

## Please write

- The name is DOOM, and stands for Data-Oriented Optimizing Machine. Files end
  in `.dm`, and the command is `doom`.
- The language is not related to the video game DOOM or its makers. Please do
  not use pictures from the game.
- It is an early version, and not ready for production.
- "As fast as C" is not correct. Some programs are as fast, and others pay for
  the checks.
