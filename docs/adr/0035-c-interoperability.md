# 0035 Import headers with Clang

Supersedes 0005 for `extern`.

## Decision

`import c "sqlite3.h";` runs Clang on the header, reads its syntax tree as
JSON, and turns the declarations into an ordinary module. Macros that are
numbers or text become constants. The C compiler decides layouts.

- `char` is `u8`, `long` is `isize`, and `i32` on Windows. Pointers are raw.
- Types with bit fields or packed layouts are opaque and only used by pointer.
- Inline functions, `long double`, and variables of one thread are left out.

`@repr("C")` gives structs and unions the layout of C. `export extern "C"`
exports functions, and `--emit header` writes their header. Variadic functions
can be called but not defined. All calls to C are `unsafe`.

GCC has no such syntax tree, so importing headers needs Clang even when
another compiler builds the program.
