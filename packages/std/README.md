# The DOOM standard library

You already have this. Every `doom` installation comes with a copy of the
standard library, and `import { Json } from "std/json";` uses it without a
line in your `doom.toml`.

Add the package when you want a fix or a new function before the next compiler
release, or when everyone who builds your project should use exactly the same
library:

```sh
doom add std
```

Your imports stay as they are. `doom.lock` remembers the version, `doom update`
moves to a newer one, and `doom remove std` goes back to the copy that came
with the compiler.

## Versions

The first two numbers match the compiler: `std` 0.4.x is for `doom` 0.4.x. The
last number counts the releases of the library, so 0.4.5 can appear without a
new compiler. When a version needs a newer compiler than yours, `doom` says so
before it builds anything.

A program has one standard library. If several packages ask for `std`, the
newest version they name is used.

## More

- [Every module and function](https://github.com/doomlang/doom/blob/main/docs/std.md)
- [The language guide](https://github.com/doomlang/doom/blob/main/docs/guide.md)
- [Report a problem](https://github.com/doomlang/doom/issues)
