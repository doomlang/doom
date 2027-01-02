# Changelog

What changed in DOOM, for people who use it. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

Until version 1.0, a new minor version such as 0.4 can break programs, and a patch
version such as 0.3.1 does not. Releases of the standard library as a package are
listed as `std`.

## Unreleased

### Added

- `doom run`, `doom test`, and `doom eval` write machine code without a C compiler on Linux,
  macOS, and Windows, for x86-64 and ARM64. Translating the compiler itself this way takes
  7 ms, and Clang takes 1.8 seconds. `--backend native` and `--backend c` choose one for any
  command.
- These programs are linked without other tools as well. After a change of a small program,
  `doom run` needs 5 ms instead of 37 ms on Linux, 12 ms instead of 340 ms on a Mac with an
  Apple processor, and about 60 ms instead of 200 ms on Windows.
- `--release` has an optimizer of its own. `doom run --release` and `doom test --release` use
  it. `doom build --release` does when there is no C compiler, or with `--backend native`.
  The compiler itself takes 0.6 seconds that way, and about 6 with Clang. Most programs are
  as fast as with Clang or up to 1.2 times slower, depending on what they do. Async
  functions are often faster. So are loops that count, add up, or look for the largest
  number, because they use vectors and still stop when a sum does not fit. `x` and `y` of a
  point go through the same steps together.
  `b[0] | b[1] << 8` and longer numbers from bytes are read at once, `rotateLeft` takes one
  instruction, and a scan that stops at the end of a text needs no further checks.
- You no longer need a C compiler to run, test, and build programs. Only C code and other
  targets still need one. `doom doctor` says what works without it.
- `doom build` writes machine code too on Linux and macOS. A debug build of the
  compiler takes 145 ms instead of 2 seconds.
- gdb and lldb show such programs as you wrote them: `break main` and `break Counter.hit`
  work, types are called `i64` and `Vector<str>`, two variables with the same name stay
  apart, and a closure shows what it captured. When a program panics, `bt` lists every
  function with its arguments.
- `tools/debugger.py` also shows maps, sets, slices, enums, and optional values.
- `doom build --backend native` also makes static libraries and, with `--freestanding`,
  programs without an operating system for x86-64 and ARM64. Those can divide 128-bit
  numbers without a library.
- `doom upgrade` installs the newest version of DOOM, or the one that you name.
  `doom upgrade --check` only says whether there is one.
- `` `${address:08x}` `` writes an integer in hexadecimal. `X`, `b`, and `o` do the same with
  capitals, in binary, and in octal, and `` `${byte:c}` `` writes the character.
- `let list = Vector.new();` needs no type when a later line decides it, such as
  `list.push(1)`. The same goes for `Map`, your own generic types, variables that start
  with `null`, and parameters of closures, as in `const add = (a, b) => a + b;`.
- `const shop: Shop = parseJson(text)?` needs no `<Shop>`, and neither do calls before `!`,
  `??`, `await`, and `expect`, as in `const port: u16 = text.parseInteger() ?? 8080`.
- `Point { ...point, x: 1.0 }` takes the other fields from `point`.
- `let i = 0;` becomes a `usize` when you compare it with a length, a `u64` when you add it
  to one, and an `f64` when you add a price. It stays an `i32` if that fits all uses.
- A struct literal needs no type where a struct is expected: `return { x, y };`,
  `connect({ port: 80 })`, and `options: Options = {}` for a parameter.
- `Vector.filled(0.0, rows * columns)` makes a vector of equal values.
- After `if (node.next != null)`, `node.next` is an ordinary value, as it is for a `const`.
- `asRef` and `asMut` of an optional value give a reference to what is inside, and `&node.name`
  can be returned as `(&String) | null`.
- `const size = isKnown ? 5 : null;` needs no type. A branch that is `null` makes the value
  optional, also in `match` and to the right of `??`.
- The value in a `Box`, `Rc`, `Arc`, `Owned`, or in the guard of a `Mutex` needs no `get()`
  any more: `box.name`, `shape.area()`, `list[0]`, `*mutex.lock() += 1`, and `&box` for a
  function that takes a reference to the value. Your own types can do the same with
  `implements Holder<T>`.
- `Owned.new` does the same as `Owned.from`.
- A function that returns `Result<void, E>` needs no `return Ok();` at its end, and a plain
  `return;` means success.
- `spawn` takes futures with a value. Its handle has `join` for the result and `cancel`:
  `const task = await spawn(load());`.
- Closures and blocks can wait: `serve(listener, async move (request) => { ... })` and
  `await spawn(async { ... })`. `async move` gives every call its own share of an `Arc` or `Rc`.
- `Response.html(200, page)` answers with a page.
- `allDone` waits for a list of futures without values.
- `serve` also takes async functions, and options as its last argument.
- `test "empty list" panics "index" { ... }` passes when the code panics with that message.
- Templates can format values: `` `${name:12} ${price:>8.2} ${id:05}` `` sets the side, the
  width, and the decimal places.
- `let (sum, count) = (0, 0);`, `let totals = [0; 4];`, and `const size = isBig ? 10 : 20;`
  also get the types of their numbers from later lines.
- Alternatives of a pattern can name parts of a value:
  `match (shape) { Square(side) | Cube(side) => side * side, ... }`, also inside of other
  patterns and after `is`.
- `const size: u64 = larger(1, 2);` and `total = items.iterate().reduce(0, (sum, item) => sum + *item);`
  need no `as u64` for the numbers. The type of the result decides.
- `names.iterate().join(", ")` joins the items of an iterator without a list.
- `Request.asText` gives the body of a request as text.
- `list[isLong ? 1 : 2..]` and `list[..isLong ? 4 : 5]` need no parentheses.
- The closure in `.mapErr((error) => Syntax(error))?` knows the error of the function.
- Variants need no name of their enum where it is known: `return Err(Missing(name));`,
  `tokens.push(Number(1))`, and `color == Red`. Patterns could already do that.
- `getMut`, `firstMut`, and `lastMut` of lists give a reference that can change an item.
- Closures that order values by subtracting or with `<` get told to use `compare`, and
  `doom fix` writes it. Messages also say how to get a number out of a `Cell`, and where
  `async` is missing.
- Editors complete what fits: the variants, fields, and variables of the expected type come
  first, each with its type and its comment, and names of other modules bring their import
  along. It also works in the middle of unfinished code, and large programs answer about
  eight times faster.
- `counts.get(key) ?? 0`, `names.first() ?? "none"`, and `lists.get(key) ?? []` work although
  these methods return references, and `user.name ?? "nobody"` for a `String | null`. So does `isLong ? list[0] : 0` with a reference on one side.
- Messages explain `10u8`, `[]const u8`, and `pointer.add(1)`, and how to loop over values
  that change: `for (const thread of &mut threads)`.
- Messages name the method that allows a change, such as `lastMut` for `last`, and the
  declaration that is missing when a type cannot be printed or compared. `doom fix` adds it.
- `?` puts an error into your own enum of errors. In a function that returns
  `Result<T, LoadError>` with `enum LoadError { Io(error: IoError) }`, `readText(path)?`
  needs no `mapErr` any more.
- `parseJson<T>(text)` reads a value from JSON in one step.
- `iterateMut` finds and changes items: `users.iterateMut().find((user) => user.id == id)`.
- `client.postJson(url, &value)` sends a value as JSON.
- `groupBy` for iterators makes a map of lists.
- Messages say to loop over `list.intoIterator()` when a loop moves the items out, how to
  call a function that belongs to a type and not to a value, and to `lock()` a mutex first.
- `async function main()` works, and tests and `doom eval` can use `await`.
- A variant with values works as a function: `read(path).mapErr(Broken)` and
  `sizes.map(Shape.Circle)`.
- `once () => T` is the type of a function that is called at most once. A `move` closure for
  it can give away what it owns: `option.map(move (size) => (name, size))`. The functions of
  `Option`, `Result`, `Cell`, `Mutex`, `ReadWriteLock`, and `Once` that call yours once take
  it. `move once () => T` also owns what it uses, for `Thread.start`, `inThread`,
  `Workers.run`, `Response.upgrade`, and `upgradeWebSocket`.
- `for await (const line of lines) { ... }` loops over things that take a while to arrive.
  It works with everything that has a method `nextAsync`.
- `AsyncBufferedReader` reads lines and exact counts of bytes from an `AsyncStream`, and
  `split` makes a part for reading and one for writing, for two tasks.
- `sendAsync` and `receiveAsync` wait for a `channel` while other tasks run, and
  `for await` loops over a `Receiver` or the connections of an `AsyncListener`.
- `every(duration)` gives a steady tick for `for await`.
- `async { await load() }` ends with the value of its last expression, as the
  specification always said.
- `i32.MAX` and `i32.MIN` are the limits of a type of numbers.
- `BufferedReader` of `std/io` reads lines and exact counts of bytes from files,
  connections, and programs, also from files that do not fit into the memory:
  `for (const line of BufferedReader.new(File.open(path)?)) { ... }`. It takes everything
  that implements the new interface `Reader`, and `Writer` is its counterpart.
- A message about the number of arguments shows what the function takes.
- Names from other languages, such as `readFile`, `getenv`, and `map.entry(...)`, lead to
  what does the same in DOOM.
- `names.contains("b")` and `names.indexOf("b")` work for a list of `String`s, without a
  copy of the text. So does everything else that compares to the items.
- `colors.contains(Red)`, `map.has(Red)`, and `sizes.contains(null)` know the type of what
  they look for, and after `let id = 5;` a `map.get(id)` makes it a `u64` if the keys are.
- `sizes.get(name).okOr(Missing(name))?` and other functions know the error that the function
  returns, so the variant needs no name of its enum.
- An optional reference compares with plain values: `tokens.peek() == Comma`,
  `list.first() == 5`, and `names.get(1) == Some(name)`.
- `(&mut lines).take(2)` takes two lines out of an iterator and leaves the others. Every
  function for iterators accepts `&mut lines`, and `&mut dyn Iterator<T>` has all methods
  of iterators, such as `map` and `count`.
- `text.splitWhere((c) => c == ',' || c == ';')` splits at every character that passes a
  test. `sortedBy` and `sortedByKey` put the items of an iterator in an order.
- Errors about borrows name the variable that still holds the borrow, as in
  `'total' can still hold the borrow`.
- `nextIf` of a `Peekable` takes the next item if it passes a test.
- `text += more;` appends to a `String`, and `name ??= value;` stores a value where there
  is none.
- `names.iterate().map(slug)` accepts a function that takes a `str`, although the items are
  references. The same goes for other types that are copied, as in `.filter(isEven)`.
- A `Vector<String>` compares with a list of literals: `names == ["a", "b"]`.
- `cloned` also works for a `Result` with a reference, and messages suggest it.
- `assertEqual(name, "a")` compares a `String` with a `str`.
- `Rc` and `Arc` can be printed and compared, and with `Box` they can be keys of a map.
  They act like the value that they hold.
- `minByKey` and `maxByKey` find the item with the smallest or largest value:
  `people.minByKey((person) => person.age)`. Slices also have `maxBy`.
- `doom fix` also copies what cannot be moved, calls functions of a type with its name,
  turns `byte.isSpace()` into `isSpace(byte)`, and completes `value ?? Err(...)`.
- `doom fix` rewrites `while (const x = next())`, `a < b ?? c`, `&self`, `T: Ordered`, and
  commas between fields. Where a list or a text should grow, it changes the declaration.
- A function that calls itself without an end stops with `panic: stack overflow`. Before,
  the system ended the program without a message.

### Fixed

- `both(graph, graph)` and `show(graph, size(graph))` work when `graph` is a `&mut Graph` and
  the functions only read it. The first argument counted as a mutable borrow before. The
  same goes for a `[]mut T` and functions that take a `[]T`.
- `(a) < (b > (c) ? 1 : 2)` and `a < b && c > (d)` are comparisons, and no longer errors
  about type arguments.
- `doom test` could count tests as passed without running them, if an earlier run was killed
  and the system gave its process number to the new one.
- Release builds with Clang 21, which comes with Xcode, could take a wrong turn: in a loop
  up to `n + k`, a condition such as `i > n` was never true. This is a mistake of Clang, and
  DOOM now turns off the step that makes it. Programs that you built with
  `doom build --release` on a Mac are worth building again.
- `let cache = Cache.new(2);` also gets its type arguments from later lines when `new` is in
  an `extend` block.
- `pointer[1] = 3` works when the variable that holds the pointer is a `const`.
- A struct or enum that contains itself is reported at the field that does it. `doom run`
  crashed with a stack overflow instead, and a generic type that contains larger and larger
  versions of itself kept the compiler busy forever.
- `doom build` compares the contents of files with those of the last build. It compared
  sizes and times, so a file from `cp -p` or a backup could leave an old program in place
  ([#20](https://github.com/doomlang/doom/issues/20)).
- `Json.parse` rejects numbers such as `1e400`, which no `f64` can hold. They became
  infinity, and `null` when written again ([#19](https://github.com/doomlang/doom/issues/19)).
- The specification says what shifts do: `<<` drops bits that leave the type, and only the
  distance is checked. It claimed more than that, while programs always worked this way
  ([#18](https://github.com/doomlang/doom/issues/18)).
- The specification and the status page name the right version
  ([#21](https://github.com/doomlang/doom/issues/21)).
- Fields and variables called `f1`, `T2`, or `d3` no longer break the C code of a program.
- `a < (f<u8>(x) > y ? 1 : 2)` is a comparison again, and not a list of types.
- `let list = [];`, `let done = Ok(1);`, and other values whose type nothing decides are
  errors again. Since 0.3.3, the compiler left them out of the program without a word, and
  all code that used them as well.
- `doom fix` writes `{ path: path.toString() }` for the short form `{ path }`, and keeps
  the rest of a file working when it corrects the name of an import.
- `doom check FILE`, `doom fix FILE`, and editors find the program around a file also in a
  repository without `doom.toml`, and prefer the program that uses the most files. Before,
  they could report correct code, and `doom fix` could change it, also in other files.
- Mistakes in generic functions are reported even if nothing calls them, for example an
  unknown name or a missing field.
- An async method can be awaited again after it changed a field that is a `str` or another
  reference. Before, the value counted as borrowed from then on.
- `Result<void, E>` can be compared, copied, and hashed, like every generic type with `void`.
- A task or thread that borrows a variable is one error and not two.
- An unknown type in the result of a function is one error, and no longer one for each `?`
  and `Ok()` in it as well.
- Arms of `match` can give a view of something that they create, like the branches of `?:`.
- A closure inside another closure can change and read the same variable.
- A mistake in `list.push(...)` is reported itself, and not the missing type of `list`.
- A reference that a method with `unsafe` code makes from a pointer inside of `self` also
  borrows from what `self` borrows. Before, a list could change while an iterator of your
  own had given away one of its items.
- Chains such as `items.iterate().map((i) => self.name(*i)).collect()` no longer keep `self`
  borrowed when their result does not refer to it.
- A declared function can be passed where a generic function takes a `move` function.

### Changed

- Numbers turn into text about 1.5 times as fast.
- `doom check` is about a quarter faster. It no longer writes C that nobody needs.
- An iterator that can change is used up by `lines.take(2)` or a loop, and is no longer
  copied in silence. Using `lines` again is an error. Write `(&mut lines).take(2)` to go on
  with the other items, or `lines.clone()` for a copy.
- A variable with a `move` function whose result can hold references, such as a future, no
  longer fits for `Response.upgrade` and `upgradeWebSocket`. Pass a closure or the name of
  a function, which work as before.

## std 0.5.0 (2027-01-01)

The library of version 0.5.0 as a package. It needs that compiler.

## [0.5.0] (2027-01-01)

Editors work with a whole project, errors explain more mistakes and fix them, and
constants can hold tables.

### Added

- A block can stand on the right of `??`, for example to print a message before it
  returns.
- Constants keep what their literals borrow. A table such as
  `const COMMANDS: []Command = &[Command { name: "add", words: &["a", "add"] }];` works,
  and so do calls inside of it, such as `embedText`.
- Methods with functions of a `void` value work, such as `andThen` and `map` of a
  `Result<void, E>`: `save().andThen(() => close())`.
- Editors rename a name in all files of a project, also exported ones, fields, methods,
  and variants. When the meaning of a place is not certain, they change nothing and say
  where. They also find references in all files, search for declarations by name, offer
  the fixes of the compiler, and show the types that you leave out.
- Messages suggest functions that need no import, such as `println` for `prinln`, and
  functions of the library for methods that do not exist, such as `isDigit(byte)`.
- `doom fix` adds the braces that are missing after `if`, `else`, `while`, and `for`.
- `await load()?` works without parentheses.
- `Request.new("GET")` takes its path from the address that a client sends it to.
- `const { previous, next } = links[0];` works for a struct that is not copied, when its
  named fields are.
- A type that does not work with a function of the library is reported where you call the
  function, no longer inside of the library.
- `sorted` puts what an iterator gives into a sorted vector.

### Fixed

- Constants must be `ThreadSafe`. Before, two threads could change an `Rc` or a `Cell` in
  a constant at the same time. Use `Arc`, `Mutex`, or an atomic number there.
- Types that are copied anyway, such as a struct of numbers, count as `Clone`. So
  `filter` works for a list of them.
- Editors and `doom check FILE` no longer report missing methods in a file of a package
  when another file of the same program adds them.
- When two borrows are in conflict, the note points to the latest one.

### Changed

- `doom = "^0.4"` in `doom.toml` names the oldest compiler that a package works with.
  Newer ones no longer refuse to build it. To exclude them, write `<0.6` behind it.

## std 0.4.1 (2026-12-31)

The library of version 0.4.1 as a package. `std/embed` needs that compiler.

## [0.4.1] (2026-12-31)

DOOM can build desktop applications, and put files into programs.

### Added

- The package [`gui`](packages/gui/README.md) opens windows with pages in HTML, CSS, and
  JavaScript on macOS, Windows, and Linux, with menus, dialogs, icons next to the
  clock, notifications, printing, and updates. Its command `gui` starts projects with
  React, Vue, Svelte, Solid, or plain HTML, and makes installers for all three systems.
  It is the first package that this project maintains next to `std`.
- `doom install NAME` installs a program from the registry, such as `doom install gui`.
- `doom docs` describes the packages that yours depends on, for example with
  `doom docs pkg/gui`.
- `[build.windows]`, `[build.macos]`, `[build.linux]`, and `[build.wasi]` in `doom.toml`
  hold C files and flags for one system.
- `console = false` under `[build]` makes programs that open no console on Windows.
- `Cell.set` stores a value without returning the old one.
- `std/embed` puts files into the program while it is compiled: `embedText`,
  `embedBytes`, and `embedDirectory`.
- Functions without a value fit where a result with a bound is expected, when `void`
  implements the interface.

### Fixed

- The compiler no longer crashes on `extend<T extends A> T implements B` when a type is
  tested for `A`, and it explains generic functions that would need endless copies.
- `createDirectories` creates missing parents on Windows for paths with `\`, and accepts
  paths that start with the name of a computer.

## std 0.4.0 (2026-12-31)

The library of version 0.4.0 as a package. It needs that compiler or a newer one.

## [0.4.0] (2026-12-31)

DOOM handles the text of all languages, opens libraries at run time, and sends files of
any size. The compiler accepts more correct programs, and explains mistakes that people
and AI agents bring from other languages.

One change can break programs: `http2` of an HTTP client only applies to encrypted
connections now. If you need it without encryption, set `http2WithoutTls`.

### Added

- `AsyncClient.download` gives the headers of a response first, and then the body part by
  part with `next`, for files that do not fit into the memory
- `Request.stream` sends a body part by part, with `Client` and `AsyncClient`, and
  `fileRequest` in `std/web` uploads a file this way
- `Vector.of([a, b])` moves values into a vector, also those that cannot be cloned, and
  `Map.from`, `Deque.from`, and `Heap.from` create collections of given items
- `Vector` has `dedup` and `dedupBy`, which remove repeated elements that follow each other
- Iterators have `collectResults`, which gives all values or the first error, and
  `collectMap` for pairs
- `std/unicode`: upper and lower case, kinds of characters, graphemes, the width of text
  in a terminal, and the forms NFC and NFD, with the data of Unicode 17
- `std/library` opens shared libraries while a program runs, such as plugins
- `File` has `lock`, `tryLock`, and `unlock`, for files that several programs use
- `text.parseInteger<u8>()` parses integers of every type, in any base up to 36
- Tuples implement `Clone` if their parts do, and `Result` prints as `Ok(5)`
- `std/watch`: a `Watcher` tells which files below a directory were added, changed, or
  removed

### Changed

- Syntax of other languages gets advice instead of `expected an identifier`: `&self`,
  `-> i32`, commas after fields, conditions without parentheses, and names that are words
  of the language. Members of a `Result` or of a value that can be null come with a way
  to get to it. A method that does not match its interface shows the declaration, and a
  mistake in a type is no longer reported again where the type is used
- `doom add` shows how to import the package, and an import that forgets `pkg/` says so
- `http2` of `Client` and `AsyncClient` is only for encrypted connections now, where the
  server says whether it knows HTTP/2. Before, requests to most `http://` addresses failed.
  If you use HTTP/2 without encryption, set the new field `http2WithoutTls`
  ([#17](https://github.com/doomlang/doom/issues/17))

### Fixed

- `Client.receive` kept the whole body in the memory if the server named its length. A
  download of 400 MB now needs 2 MB instead of 420 MB
- The type of a variable reaches the items of a generic call: `const v: Vector<u64> =
  collect([1, 2])` and `Vector.of([Owned.from(a), Owned.from(b)])` for a
  `Vector<Owned<dyn Shape>>` compile without further types
- Text and references that are read through a value of a map or list, such as
  `return *names.get(key)!`, no longer count as borrowed from the map itself
- A mistake inside of a closure that is passed to a function such as `Thread.start` is
  reported itself, instead of `the type arguments cannot be inferred here`
- `sum` and `product` work with iterators over references, such as `list.iterate().sum()`
- `library.symbol<extern "C" (f64) => f64>("cos")` and other calls with the type of a C
  function between `<` and `>` can be parsed
- An `if` without `else` can be an arm of a `match` whose value nobody uses
- Closures know the `Result` that the call around them should give, so that
  `return mutex.with((value) => Ok(...))` needs no type
- `NpmRange` accepts ranges with a number after an `x`, such as `2.x.0`, and with build
  metadata after a part of a version ([#16](https://github.com/doomlang/doom/issues/16))

## std 0.3.3 (2026-12-31)

The library of version 0.3.3 as a package. It uses new parts of the language, so it needs
that compiler or a newer one.

## [0.3.3] (2026-12-31)

Patterns work in more places, your own types can have operators, and the library covers web
applications, async WebSockets, XML, ZIP archives, and programs for the terminal.

The compiler also finds more references that would outlive their value. A program that
stops compiling because of this had a bug, and the message names the place.

### Added

- Type parameters can stand for numbers: `struct Matrix<T, const ROWS: usize,
  const COLUMNS: usize>`. Functions infer them from the length of an array.
- Operators for your own types: `+`, `-`, `*`, `/`, and `%` call the methods of the
  interfaces `Add`, `Subtract`, `Multiply`, `Divide`, `Remainder`, and `Negate`. `Scale`
  is for a factor of another type. `BigInt` and `Duration` have them.
- The last parameters of a function can have default values, as in `limit: usize = 10`,
  and so can type parameters: `struct Counter<T, N = u64>`.
- `const { x, y } = point;` takes structs apart, also in loops and in `match`, where
  fields can be compared: `{ x: 0, y } => y`.
- `const [first, .., last] = array;` takes arrays apart, and moves the elements out.
- `value is pattern` compares with a pattern in any condition and names the parts:
  `while (queue.pop() is Some(job))`. After `if (!(shape is Circle(radius))) { return; }`,
  `radius` can be used.
- Patterns for lists: `match (args) { ["add", ..names] => ..., [] => ... }`. They work for
  arrays, slices, and `Vector`.
- Two elements of an array can be changed at once if their indices are different constants
- Guards of `match` can check for `null` like `if`, and use the value.
- Fields can have default values, as in `port: u16 = 80;`. Literals can leave them out, and
  `FromJson` uses them for fields that are missing.
- `if` with an `else` gives a value everywhere, and `??` can be followed by `return`,
  `break`, or `continue`.
- `map[key]` reads and changes the entries of `Map` and `SortedMap`, and `map[key] = value`
  adds them. Your own types get this with the methods `at`, `atMut`, and `set`.
- `std/testing` with `assertEqual`, `assertText`, and `assertNear`, which show both
  values when a test fails.
- `std/web` for web applications: a `Router`, forms, uploaded files, cookies, and
  `fileResponse` for files of a directory.
- `std/crypto`: signatures with `SigningKey` (Ed25519), shared secrets with
  `ExchangeKey` (X25519), and `hashPassword`, `checkPassword`, and `scrypt`.
- `std/sync`: `ReadWriteLock`, `Once` for values that the first thread creates,
  `waitFor` on `Condition`, and `receiveWithin` on `Receiver`.
- `reverse` for the items of slices and vectors, and for the entries of a `SortedMap`, which
  also has `getOrSet`, `keys`, and `values`.
- Iterators have `maxBy`, `filterMap`, `skipWhile`, `peekable`, `partition`, `product`, and
  `minBy`.
- `cloned` copies what references point to: `names.first().cloned()` for one value, and
  `iterate().filter(...).cloned()` for all items of an iterator.
- `std/memory` has `pointerRead`, `pointerWrite`, `sliceFrom`, and the other operations for
  containers that manage their own memory, and the guide shows how to write one.
- `SortedMap` finds keys of other types that compare with its own, as `Map` does:
  `ages.get("Eve")` and `ages[5]`, without `&` or `toString()`.
- Arrays implement `Clone` if their elements do, and arrays, slices, and vectors have an
  order: `[1, 2] < [1, 3]`.
- `std/zip` reads and writes ZIP archives, and `extractZip` unpacks them safely.
- `std/ascii` tells letters, digits, and spaces apart, byte by byte.
- `std/xml` reads and writes XML, such as feeds, SVG images, and the files in office
  documents.
- `std/fs`: `walkDirectory` and `createTemporaryDirectory`.
- `std/http`: `Response.stream` sends a body part by part, and `receive` on `Client` hands
  out a download while it arrives. Both work for bodies that do not fit into the memory.
  `serverEvent` in `std/web` writes events for browsers.
- `std/terminal` for programs that people use in a terminal: colors, single keys with
  `Keyboard`, `readPassword`, `windowSize`, and `textWidth`.
- `std/net`: `connectLocal` and `bindLocal` connect programs on one computer through a path,
  known as Unix domain sockets. Servers of `std/http` accept them with `AsyncListener.from`.
- `DateTime` has `plus`, `plusMonths`, `since`, `fromDate`, `startOfDay`, and `dayOfYear`, and
  `toText` and `parseText` for forms such as `"%d %b %Y"`.
- `String` has `pop`, `insert`, and `removeRange`, and `padStart` and `padEnd` can fill with
  other characters than spaces.
- `std/websocket` for async programs: `upgradeWebSocket` answers a request of a server from
  `std/http`, `AsyncWebSocket.connect` is the client, and a `WebSocketSender` sends from
  any thread. Pages of other websites are refused unless you allow them.
- `Response.upgrade` and `AsyncClient.upgrade` leave HTTP for a protocol of your own.
- `std/async`: `connectWithin` connects without keeping other tasks waiting, also while
  it looks up the name, and `inThread` runs work on a thread of its own.

### Fixed

- `await` releases what a call borrowed as soon as it has the result. Before, a loop such as
  `while (await socket.receive() is ...)` could not use `socket` in its body
- `Grid.new(3)` finds functions that are written in an `extend` block, and infers the type
  arguments. Before, it needed `Grid<i32>.new(3)`
- `(x): i32 => x + 1` works without a type for `x`, as the specification says
- The compiler notices when a function given to `with` on `Mutex` or `update` on `Cell`
  returns a reference to the value inside, which others can change or free afterwards.
  If your program stops compiling because of this, return a copy
- The compiler checks what closures do with references in captured variables: storing
  them, handing them to threads, and changing a value while something still refers to it.
  These were gaps that could lead to references to freed memory. If your program stops
  compiling because of this, the message names the place
- Calls through `&mut dyn` no longer keep their arguments borrowed when no type behind the
  interface keeps them
- Assigning to a borrowed variable is reported once, not twice
- Clearer errors for variants without names for their values, `..` in patterns for structs,
  and names that other languages use, such as `unwrapOr` and `position`
- A wrong function or variant gets a suggestion, or the list of what the type has:
  `Regex has no function 'new', it has 'parse', 'escape'`
- An import from the wrong module of the library names the right one
- An unknown type for a type parameter could crash the compiler
- An error in a closure no longer leads to more errors where it is used
- Errors in a type no longer lead to more errors inside of the library
- The compiler notices when a reference that is stored in a `Mutex` through the guard of
  `lock` ends before the mutex
- `map.get(5)` works for maps whose keys are not `i32`, and `has` and `remove` too.
  Arrays and tuples adapt in the same way, as in `map.get((1, 2))`
- Changing items of a `Deque` with brackets, as in `queue[0] = 1`, was always an error
- `AsyncClient` no longer keeps other tasks waiting while it connects
- Connecting to a name with several addresses tries the next one after a moment instead of
  waiting for the first to fail, which took seconds for `localhost` on Windows
- `metadata` and `exists` work for sockets with a path on Windows
- A thread that locks a `Mutex` twice gets a panic instead of waiting forever. On WASI it
  got access twice

## std 0.3.1 (2026-12-31)

The library of version 0.3.2 as a package, for every compiler since 0.3.0. If your
`doom.toml` names `std`, run `doom update` to get its security fixes.

## [0.3.2] (2026-12-31)

This version closes security holes in the standard library. Please update, and build your
programs again.

### Security

- `Client` in `std/http` kept sending its own headers, such as `Authorization` and
  `Cookie`, after a redirect to another server
- Servers end connections of clients that send or read too slowly, that break streams of
  HTTP/2 on purpose, or whose requests could be understood in two ways
- A strange status line of a server stopped programs that use `Client`
- TOML with extremely nested keys and patterns for regular expressions with huge
  repetitions could use up the memory or the stack
- On Windows, `Command` ran programs from the current directory before those in `PATH`,
  and arguments for batch files could contain commands
- `removeTree` follows no link that somebody puts into the directory meanwhile
- `Child` never signals another process that got the number of one that ended
- Masks of WebSocket messages come from the system, so that nobody can guess them
- `std/log` escapes control characters, which could forge lines

### Added

- `AsyncClient` in `std/http` sends several requests at the same time, with HTTP/2 over
  one connection ([#13](https://github.com/doomlang/doom/issues/13))
- `extractTar` in `std/tar` unpacks archives from anybody and never writes outside of the
  directory
- Integers have `checkedPow`, `saturatingMul`, `isPowerOfTwo`, and `nextPowerOfTwo`

- Maps, sets, deques, and sorted maps have `intoIterator`, which takes the entries out
  without copies ([#12](https://github.com/doomlang/doom/issues/12))
- `NpmRange` in `std/semver` understands version ranges as npm does, such as
  `^1.2 || 2.x` ([#15](https://github.com/doomlang/doom/issues/15))
- `hardLink`, `symbolicLink`, `readLink`, `isSameFile`, and `File.createPrivate` in
  `std/fs` ([#11](https://github.com/doomlang/doom/issues/11))
- `Command.rawArg` passes text to programs on Windows that have their own rules for
  quotes ([#14](https://github.com/doomlang/doom/issues/14))
- A warning when `!` follows a null check and unwraps a `Result` inside, which can stop
  the program ([#10](https://github.com/doomlang/doom/issues/10))

### Fixed

- SHA-512 was wrong for some lengths of the input
  ([#4](https://github.com/doomlang/doom/issues/4))
- `writeAtomic` works when several threads or programs replace the same file. It keeps
  the permissions, and leaves nothing behind when it fails
  ([#5](https://github.com/doomlang/doom/issues/5))
- Short relative paths work on Windows when the working directory is long
  ([#6](https://github.com/doomlang/doom/issues/6))
- `copyFile` onto the same file is an error. It left an empty file before
- `unpackTar` reads archives without empty blocks at the end
  ([#9](https://github.com/doomlang/doom/issues/9))
- `get` and `find` work on slices of references
  ([#7](https://github.com/doomlang/doom/issues/7))
- A slice that comes out of a map can outlive the map if its bytes belong to something
  else ([#8](https://github.com/doomlang/doom/issues/8))
- `toBase` and rotations work for integers with 128 bits, and `Random.range` for ranges
  wider than half of `i64`
- `capture` in `std/process` ends on time when the program leaves others behind
- Time limits below a millisecond no longer mean no limit
- Dates that an offset moves out of the known years, versions with extremely long numbers,
  and the largest version number are errors instead of stopping the program
- The compiler notices references that `Box`, `Rc`, `Cell`, `Arena`, `Mutex`, `swap`, or a
  vector made from a slice keep for too long. If your program stops compiling because of
  this, it used memory that was already free

## [0.3.1] (2026-12-31)

Mostly fixes for Windows. If you use DOOM there, please update.

### Fixed

- Building works with Clang from llvm.org, which uses the linker of Visual Studio.
  Before, every program failed with "could not open '8388608'"
  ([#2](https://github.com/doomlang/doom/issues/2))
- With that Clang, shared libraries export their functions, static libraries no longer
  need `ar`, and 128-bit integers can be divided
- Paths with `\` work in commands. `doom run src\main.dm` did not find the files that
  `main.dm` imports
- `DOOM_CC` and `--cc` accept a path with spaces, such as
  `C:\Program Files\LLVM\bin\clang.exe`
- `doom install` and `doom build -o NAME` add `.exe` on Windows, and `doom install` finds
  the home directory without `HOME`
- Source files, TOML, and JSON can start with a byte order mark, which some editors on
  Windows write
- `doom fmt` keeps the line endings of a file from Windows instead of mixing two kinds

## [0.3.0] (2026-12-31)

The first release. There is nothing to upgrade from, so this is a tour of what is in
it. The [status page](docs/status.md) has the known limits.

### Language

**The basics**

- Syntax close to TypeScript: `const` and `let`, arrow functions, template literals,
  `import` and `export`, and types after a colon
- Integers from 8 to 128 bits, `f32` and `f64`, tuples, arrays, and slices
- Arithmetic, casts, and indexes are checked in every build, release builds included.
  `wrappingAdd`, `checkedAdd`, and `saturatingAdd` are there for when you want
  something else
- Structs, enums whose cases carry values, and `match`, which has to cover every case
- Destructuring, ranges, labeled loops, and `defer`
- Text is always UTF-8. `String` owns it, and `str` is a view of it

**Memory and safety**

- Every value has one owner and is freed when the owner goes away. There is no garbage
  collector
- References are checked while compiling, and you never write a lifetime
- `T | null` for values that can be missing, and `Result<T, E>` with `?` for errors.
  `?` also turns errors into text for functions that return `Result<T, String>`
- `unsafe` blocks for raw pointers and C. All other checks stay on inside

**Abstraction**

- Generics, compiled separately for each type
- Interfaces with default methods, for generic code and as `&dyn Interface`
- `extend` adds methods to existing types, even to `i32`
- The compiler writes `Clone`, `Display`, `Equal`, `Ordered`, `Hashable`, `ToJson`,
  and `FromJson` for you
- `comptime` runs ordinary functions while compiling, and `std/reflect` looks at the
  fields of a type

**Doing several things at once**

- Threads without data races: the compiler rejects values that are not safe to share
- `async` and `await` without a built-in runtime. Programs that do not use them carry
  nothing for them
- `simd<T, N>` for calculating with several numbers at once, on every processor
- `kernel` functions, which run for every index of an array on all cores, or on the
  graphics card if that is faster

**Working with C**

- `import c "sqlite3.h";` makes the functions, types, and constants of a header
  available
- `export extern "C"` and `--emit header`, `lib`, or `shared` for using DOOM code from
  other languages

### Standard library

- **Text and numbers:** regular expressions that never take exponential time, integers
  of any size, mathematics, random numbers, UUIDs, and semantic versions
- **Collections:** `Vector`, `Map` and `Set` that keep the order of their entries,
  `SortedMap`, `Deque`, `Heap`, `BitSet`, and arenas
- **Files and programs:** files, directories, paths, child processes, command line
  arguments with generated help, and buffered input and output
- **Network:** TCP and UDP, TLS for clients and servers, HTTP/1.1 and HTTP/2 for
  clients and servers, and WebSockets
- **Formats:** JSON, TOML, CSV, tar, gzip, zlib, base64, hexadecimal, and URIs
- **Security:** SHA-1, SHA-256, SHA-512, HMAC, keys from passwords, and encryption with
  a shared key. None of it has been reviewed by outsiders yet
- **Threads:** `parallelFor` and `parallelMap`, `Arc`, `Mutex`, atomics, conditions,
  and channels
- **Async:** an executor with timers, sockets, timeouts, and worker threads
- **Time:** durations, dates, and time zones
- **Development:** log lines, readable output for any value, and benchmarks

### The `doom` command

- `doom new`, `run`, `build`, `check`, `test`, `bench`, and `install`, and `doom watch`
  to repeat one of them whenever you save
- `doom eval` runs a piece of code without a file, usually in a few milliseconds
- `doom fmt` formats, and `doom fix` applies the fixes that the compiler suggests
- `doom docs` has the guide, the specification, and the library in your terminal, for
  the version you installed. `doom doc` writes a reference for your own code
- `doom doctor` checks your installation
- Suggestions for misspelled commands and names, and completions for bash, zsh, and
  fish

### Packages

- Dependencies from [doompkg.org](https://doompkg.org), Git, and directories, with a
  lock file that stores versions and checksums
- `doom publish`, after a login in the browser. GitHub Actions and GitLab CI can
  publish without a stored password
- `doom yank` takes back a broken version without breaking those who use it
- Warnings for versions that are deprecated or have a known security problem
- `doom = "^0.3"` in `doom.toml` names the compilers that a package works with
- The standard library is also the package `std`, so you can get a fix before the next
  release of the compiler

### Editors and debuggers

- `doom lsp` shows errors while you type, completes names, jumps to definitions, finds
  references, renames, and formats
- An extension for VS Code, and settings for Neovim and Helix
- Breakpoints, stepping, and variables in gdb and lldb

### GitHub Actions

- `doomlang/setup-doom@v1` installs DOOM in a workflow, and caches compiled files and
  packages between runs

### AI agents

- `--json` for errors, suggested fixes, and the results of tests and programs
- `doom mcp` serves checking, running, testing, formatting, and the documentation over
  the Model Context Protocol
- `doom skill` installs a skill, with which Claude Code, Codex, Cursor, and other agents
  know the tools and the language from the start
- `doom docs agents` has the language on one page, and new packages contain an
  `AGENTS.md` that points there

### Systems

- Linux with glibc 2.35 or newer, or musl, on x86-64 and ARM64
- macOS on ARM64 and x86-64
- Windows on x86-64
- WebAssembly with WASI, without threads, processes, and sockets
- Programs without an operating system
- Building for all of them from one computer, for example with `--cc "zig cc"`

The compiler is written in DOOM and builds itself. It needs Clang 14 or GCC 11, or
newer versions of them.

[0.5.0]: https://github.com/doomlang/doom/releases/tag/v0.5.0
[0.4.1]: https://github.com/doomlang/doom/releases/tag/v0.4.1
[0.4.0]: https://github.com/doomlang/doom/releases/tag/v0.4.0
[0.3.3]: https://github.com/doomlang/doom/releases/tag/v0.3.3
[0.3.2]: https://github.com/doomlang/doom/releases/tag/v0.3.2
[0.3.1]: https://github.com/doomlang/doom/releases/tag/v0.3.1
[0.3.0]: https://github.com/doomlang/doom/releases/tag/v0.3.0
