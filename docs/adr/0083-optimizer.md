# 0083 An optimizer of our own

Extends [0078](0078-machine-code.md) and [0082](0082-programs-without-tools.md).

## Context

Programs that only run once no longer went through a C compiler, as long as nobody asked for
speed. With `--release`, everybody waited for Clang again. Most of that time does not depend on
the program: optimizing a program of one line took as long as starting Clang, reading the
headers, and linking. And without a C compiler, `--release` did not work at all.

## Decision

With `--release`, machine code comes from an optimizer between MIR and the instructions.

**A second form, only for optimized code.** 0078 left one out, because a debug build gains
nothing from it. An optimizer does. In `graph.dm`, every value is computed in one place and never
changes, and a choice at the start of a block picks between values from the blocks before it.
Debug builds still go straight from MIR to instructions.

**The steps**, each in a file of its own:

1. `translate` turns MIR into graphs. `simplify` and `flow` remove what has no effect, compute
   what is known, and drop checks that a condition before them covers. `recursion` turns a call
   of a function to itself at its end into a loop, and `split` takes optional numbers that travel
   as one value apart where they meet.
2. `specialize` copies functions for the functions they receive, so that sorting with a
   comparison does not call it through a pointer.
3. `inline` puts small functions in the place of their calls, beginning with those that call
   nobody else.
4. `answers` looks back at the branches before a comparison. A search that found something has
   asked already whether there is anything, and its caller asks again.
   `joins` asks once where two comparisons lead to the same place, such as `c >= 'a' && c <= 'z'`.
   `select` turns short branches into choices, and adds zero where a branch skips a sum.
   `loops` moves work out of loops, `unroll` replaces short loops by their rounds, and `stores` removes writes that nobody reads. `orders` removes
   checks that follow from how an index moves: a scan that stops at the end of a text cannot be
   outside of it. `collapse` makes one loop out of a search inside of a loop, which is what
   `list.iterate().filter(test).sum()` is. `counters` lets a loop count in the width of its
   index, `indices` gives one to loops over iterators, and `reload` keeps what a loop read behind
   a reference in a register.
5. `ranges` compares once before a loop instead of in every round. If all checks will pass, a copy
   of the loop without them runs. If not, the original runs and stops at the same element with the
   same message as always.
6. `vectorize` lets simple loops work on 16 bytes at a time. They may compare, choose, count, and
   look for the smallest or largest number, and a sum may be wider than the numbers in it. If an
   addition does not fit, the original loop repeats these rounds and stops where it always did.
   Whether two lists overlap is tested when the program runs. `pairs` does the same outside of
   loops, for two floats that are next to each other in a struct and go through the same steps.
7. `divide` turns divisions by constants into products. `gather` reads bytes that form one number
   at once, in either order. `bits` finds the shifts that turn a number around, which is most of
   what hashes and ciphers do, and adds the answer of a comparison to a counter.
8. `merge` writes small constants that are next to each other at once.
9. `early` finds returns before the first call. They need no frame, which helps most functions
   that call themselves.
10. `registers` finds a register for every value, and the writers for `arm64` and `x64` do the rest.
    Blocks that rarely run, such as those before a panic, go to the end of the function.

**Async functions keep little.** A debug build has all variables of an async function on the heap,
because its stack is gone while it waits. `waiting` finds those that are needed afterwards. Only
these move to the heap, or are copied there when the function waits, and the others live in
registers like everywhere else.

**Checks stay.** An optimized program stops for the same reasons and with the same message as a
debug build, as it always did through C.

**It checks itself.** `verify` looks at every finished function: each value has to exist before
something uses it, whatever way the program takes. If a step got that wrong, the function takes
the path of debug builds and stays correct. With `DOOM_STRICT=1` the compiler stops instead and
says where, which is how all tests run.

**Nothing has to be translated.** A function with something the optimizer does not know takes
the path of debug builds. Both kinds can call each other. So new features of MIR need no
support here on the first day.

**Who uses it.** `doom run`, `doom test`, and `doom eval` do with `--release`. `doom build
--release` and `doom bench` keep using C if there is a C compiler, because people build such a
program once and use it often, and Clang is still better. `--backend` overrides both.

## Alternatives

- **LLVM as a library** would give the speed of Clang without its start. It is many times larger
  than all of DOOM, it takes most of the time that we want to save, and its interface changes
  with every version.
- **Cranelift or QBE** are small and fast to compile with. They would be a dependency in another
  language, and they do not know what DOOM knows, such as which references are the only one.
- **Improving the code of debug builds bit by bit.** Without a form that separates values from
  variables, every improvement has to prove again that nothing changed in between.

## Measurements

On an Apple M5. The programs are in `bench/`, and the times are those of the processor.

| | Clang, `-O2` | Ourselves |
|---|---|---|
| async | 116 ms | 46 ms |
| calls | 89 ms | 88 ms |
| fannkuch | 116 ms | 127 ms |
| mandelbrot | 88 ms | 92 ms |
| matrix | 56 ms | 57 ms |
| nbody | 54 ms | 70 ms |
| sieve | 84 ms | 60 ms |
| sorting | 53 ms | 55 ms |
| trees | 41 ms | 47 ms |
| vectors | 22 ms | 23 ms |
| words | 54 ms | 61 ms |
| the compiler checks itself | 0.31 s | 0.35 s |
| code for the compiler | 5.5 to 7 s | 0.6 s |
| size of that code | 2.8 MB | 3.2 MB |

## How it is tested

`tools/backends.py`, `tools/calls.py`, and `tools/loops.py` write random programs and compare them
with what comes out of C, including where they stop. `loops.py` is for steps 5 and 6: lists that
overlap, sizes around those of vectors, and indexes that are wrong in the last round. `scans.py` is
for `orders` and `fields.py` for `pairs`, and both compare with debug builds. `vectors.py` is for
the types of `std/simd`.
`waits.py` is for async functions, with values that tell when they are destroyed, and work that is
canceled halfway. CI also builds the compiler with the optimizer and runs all tests of the language
with the result.

## What is missing

Functions that call C functions with a variable number of arguments are not optimized. Inside of
loops, values that do not fit into registers cost more than they should, and independent statements
are only combined into vectors if they compute with floats, and only two at a time. Loops
that stop early, such as a search, and sums of `i32` in an `i32` do not use vectors yet.
