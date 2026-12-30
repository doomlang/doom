# 0041 Run pieces of code inside the compiler and serve agents

## Decision

People and AI agents check their work with the same commands. `doom eval` and
`doom test -` accept pieces of code without `main` or imports. `--json` gives
results as data, `doom fix` applies fixes that come with errors, `doom docs`
reads the installed documentation, and `doom mcp` offers all of this over the
Model Context Protocol on standard input and output.

Pieces of code run in the interpreter for compile-time code when they only
compute and print. Output is held back until the end. When the code needs
anything else, such as files, threads, time, C functions, or more than five
million steps, the output is discarded and the code is compiled. Effects
therefore never happen twice. Panics have the same text, place, and status.

The interpreter uses the sizes and offsets of compiled code. A test runs the
language and library tests in it and compares the outcome with compiled code.

`@caller` marks functions whose failures are reported at their call, such as
`expect`. The generated function gets the place as a hidden argument.

## Measurements

`doom eval '1 + 2'` with an empty cache takes 7 ms on an Apple M5. Compiling
and linking the same program takes about 60 ms, and macOS examines each new
program for another 150 to 250 ms unless the terminal is a developer tool.
