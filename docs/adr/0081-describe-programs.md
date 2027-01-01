# 0081 Describe programs to debuggers

Extends [0078](0078-machine-code.md) and [0080](0080-more-processors.md).

## Context

`doom build` still went through C, for one reason: a debugger could not read our machine code.
What it showed with C was not great either. Functions had names such as
`f320527150548_main`, types were called `T709780984727_Shape`, and every temporary value was
in the list of variables. The C compiler knew nothing better, because it never saw DOOM.

## Decision

The compiler describes its machine code in DWARF 4, which gdb and lldb both read.
`doom build` therefore writes machine code by default where we also link: on Linux, and on
Macs with an Apple processor. [0082](0082-programs-without-tools.md) adds the other Macs.

- **Only what someone wrote.** Variables without a name are left out. Functions and types have
  their names from the source, such as `Vector<i32>.push`.
- **Places come from the code generator.** A local has one place for the whole function, so one
  entry per variable is enough. Lists of places that change with every instruction are what
  makes this format large and optimized programs hard to debug.
- **Scopes only where they matter.** A function with two variables of the same name gets blocks
  for them, which follow from the instructions that end a scope. Code for failures is at the end
  of a function but belongs to the block where the failure happened, so a block can have several
  ranges.
- **Enums are unions** of a tag and one struct for each variant. The format has an entry for
  variants, but lldb ignores it for everything that is not Rust or Swift.
- **The language is said to be C**, because debuggers need one they know to read expressions.
- **The way back to callers is described as well**, for our functions and for those of the
  runtime. Otherwise `bt` stops at a panic, which is where it is needed most. On macOS, `linker`
  translates the compact form that Clang writes, and on Linux `elflink` keeps `.eh_frame`.
- **Threads write their own part**, next to the code they translate. Putting the parts together
  only adds the distances, so describing the compiler takes about 2 ms.
- **On macOS, the tables are inside the program.** The linker of the system leaves them in the
  object files and only notes where those are. A program that carries them can be moved.

`doom run`, `doom test`, and `doom eval` leave all of this out.

## What is missing

Windows has debuggers that read another format, PDB, so `doom build` keeps using C there. So do
programs with libraries or C files on a Mac, because the linker of the system drops what it finds
in a strange object file. A breakpoint on `main`
stops twice on Linux when the linker of the system is used, because C has a function with that
name too.

## How it is tested

`tests/tools/debugger.dm` starts a program in gdb or lldb and compares what they print. CI runs
it on Linux with both processors and on macOS.

## Measurements

A debug build with an optimized compiler, on an Apple M5:

| | C | Machine code |
|---|---|---|
| the compiler, changed | 1966 ms | 145 ms |
| translating it | 1792 ms | 9 ms |
| linking it | 42 ms | 12 ms |
| a small program, changed | 60 ms | 14 ms |
