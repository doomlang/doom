---
name: doom
description: Write, check, test, and publish programs in the DOOM programming language (.dm files, doom.toml). Use it whenever a project contains .dm files or a doom.toml, or when somebody asks for DOOM code. It is a systems language and not the video game.
license: MIT
---

# Writing DOOM

DOOM looks like TypeScript and manages memory like Rust, without lifetimes. You
have probably seen little of it, so look things up and try them out instead of
guessing. This file has the whole language in short.

## Start

1. Run `doom version`. If the command is missing, ask before you install it:
   `curl -fsSL https://doom-lang.org/install.sh | sh` on macOS and Linux, or
   `irm https://doom-lang.org/install.ps1 | iex` on Windows. Without `doom`, the
   documentation is at https://doom-lang.org/llms.txt.
2. Look for a `doom.toml`. It describes a package, and commands without a file
   work on that package. If there is none, `doom new NAME` creates a package, and
   `doom new NAME --lib` a library. A single `.dm` file needs no package.
3. Read the rest of this file before you write code.

A package looks like this:

| Path | |
|---|---|
| `doom.toml` | name, version, and dependencies |
| `doom.lock` | exact versions of the dependencies. Never edit it |
| `src/main.dm` | the program, with `function main()` |
| `src/lib.dm` | what a library exports |
| `target/` | results of builds, not for Git |

Tests are `test "name" { ... }` blocks next to the code. `doom add NAME` adds a
package from the registry, and `doom search WORDS` finds one.

## While you work

- Try an idea with `doom eval` before you build on it.
- Run `doom check --json` after every change, and `doom fix` when errors come with
  fixes. Read the message: it names the place and the reason.
- Never invent functions of the standard library. `doom docs std/json` shows what a
  module has, and `doom docs Vector.push` one function.
- When the compiler reports a borrow or a move, change who owns the value. Add
  `.clone()` only if a copy is really needed.
- Add tests for new behavior.
- In GitHub Actions, install DOOM with `uses: doomlang/setup-doom@v1`. It also caches
  compiled files and packages.

## Before you finish

Run `doom fmt`, `doom check`, and `doom test`. All three have to succeed. A
published version stays public, so run `doom publish` only when somebody asked for it.

## Tools

| Command | |
|---|---|
| `doom eval 'CODE'` | run a piece of code and print the value of its last expression |
| `doom check --json [FILE]` | errors with positions, and fixes when there are any |
| `doom fix [FILE]` | apply these fixes, such as missing imports |
| `doom test --json [FILE]` | result and output of every test |
| `doom docs QUERY` | this page, `guide`, `spec`, `std/json`, `Vector.push`, or any words |
| `doom fmt [FILE]` | format |

When you are not sure how something behaves, try it with `doom eval`. Most pieces
of code take about ten milliseconds. They need no `main` and no imports from the
standard library. Write `-` instead of the code to read it from standard input,
which avoids quoting. Exit codes are 0 for success, 1 for errors, and 101 for a
panic.

```sh
doom eval 'const v = Vector.from([3, 1, 2]); v.iterate().map((x) => *x * 2).collect()'
doom eval --json - < piece.dm
doom test --json - < piece_with_tests.dm
```

### Results as JSON

With `--json`, the result is one object. `ok` says whether everything worked.

| Field | |
|---|---|
| `diagnostics` | list of `severity`, `message`, `file`, `line`, `column`, and `fix` |
| `status` `stdout` `stderr` | after `run` and `eval` |
| `timedOut` | the program ran longer than `--timeout SECONDS`, 10 by default |
| `passed` `failed` `tests` | after `test`, with `name`, `ok`, and `output` of each test |

## The language on one page

DOOM looks like TypeScript and manages memory like Rust, without lifetimes.

```typescript
import { readText } from "std/fs";

// Derived methods need no body.
struct User implements Clone, Display, Equal {
    name: String;
    age: i32;

    function new(name: str, age: i32): User { return User { name: String.from(name), age: age }; }
    function greet(self: &User): String { return `Hi ${self.name}`; }
    function birthday(self: &mut User): void { self.age += 1; }
}

enum Shape {
    Dot,
    Circle(radius: f64),
    Box(width: f64, height: f64),
}

function area(shape: &Shape): f64 {
    return match (shape) {
        Dot => 0.0,
        Circle(radius) => 3.14159 * *radius * *radius,
        Box(width, height) => *width * *height,
    };
}

function parse(text: str): Result<i32, String> {
    const value = text.trim().parseI32().okOr(`not a number: ${text}`)?;
    return Ok(value * 2);
}

function largest<T extends Ordered>(items: []T): &T | null {
    let best = items.first();
    for (const item of items) { if (best == null || item > best!) { best = item; } }
    return best;
}

function main(): Result<void, String> {
    let user = User.new("Ada", 36);
    user.birthday();
    println(`${user.greet()}, ${user.age}`);

    let counts = Map<String, i32>.new();
    for (const word of "a b a".split(" ")) { *counts.getOrSet(word.toString(), 0) += 1; }
    for (const (word, count) of &counts) { println(`${word}: ${count}`); }

    println(area(&Shape.Circle(1.0)) > area(&Shape.Dot));
    println(parse("21")?);
    println(*largest([3, 9, 4])!);
    const text = readText("missing.txt").ok() ?? String.from("no file");
    println(text);
}

test "parse" {
    assert(parse(" 4 ").ok() == 8);
    assert(parse("x").isErr(), "letters are not numbers");
}

test "no first number" panics "index" { const _ = [1, 2][2..][0]; }
```

## Common mistakes

- Statements need semicolons, blocks need braces, conditions must be `bool`.
- Parameters and results need types. The last ones can have default values:
  `(name: str, count: i32 = 1)`. There are no parameters with `?`, no
  overloads, no classes, no exceptions, and no `undefined`.
- `+ - * / %` and `-x` work on your types when they implement `Add`, `Subtract`,
  `Multiply`, `Divide`, `Remainder`, or `Negate`. `implements Scale<f64>` with
  `scale(self: &Self, factor: f64)` allows `value * 2.0`.
- Fields of structs end with `;`, cases of enums and `match` with `,`. The
  payload of an enum case has names: `Circle(radius: f64)`.
- Numbers never convert on their own: write `count as i64`. Integer literals
  are `i32` unless the context decides, and so are variables that start with one:
  `let i = 0; while (i < text.length)` makes `i` a `usize`. Indexes and lengths are `usize`.
  Overflow, wrong casts, and wrong indexes stop the program. `i32.MAX` and `i32.MIN` are limits.
- `'a'` is a `u8`. `"text"` is a `str`, a view. `String.from("text")` and
  `` `template` `` are a `String`, which owns its text. A `&String` can be
  passed as `str`.
- `length` is a field of text, arrays, slices, and all collections, not a
  method. What has to be counted has `count()`: iterators, `Json`, `BitSet`.
- `for (const x of items)` gives references, so use `*x`. `for (const x of
  0..n)` gives numbers. `for (const x of vector.intoIterator())`
  takes the elements out of a vector.
- Closures of `map`, `filter`, and `some` get references as well:
  `items.map((x) => *x + 1)`.
- `==` compares values. Comparing a reference with a value needs `*`.
- Errors are values: `Result<T, E>` with `?`, `match`, `.ok()`, or
  `.expect("why")`. An unused `Result` is an error, `const _ = f();` ignores it.
  `?` turns errors into text when the function returns `Result<T, String>`, and
  puts them into an enum such as `enum LoadError { Io(error: IoError) }` when one
  variant holds exactly that type.
- `` `${name:12} ${price:>8.2} ${id:05}` `` sets side, width, and decimal places in a
  template. Use it instead of `padStart` and `toFixed`. `` `${n:x} ${n:08b} ${byte:c}` ``
  writes an integer in hexadecimal, in binary, and as a character.
- Where the enum is known, its variants need no name of it: `return Err(Missing(name));`,
  `paint(Red)`, `color == Red`. Otherwise write `Color.Red`. A variant with values also
  works as a function: `.mapErr(Broken)`, `sizes.map(Shape.Circle)`.
- `const { x, y: height } = point;` takes a struct apart, also in `for` and
  `match`. Patterns never repeat the type: `{ x: 0, y } => y`, not `Point { x: 0, y }`.
- `map[key]` panics without such a key, `map.get(key)` gives `&V | null`.
  `map[key] = value` adds or replaces. Keys of a `Map<String, V>` are owned:
  `map["a".toString()] = 1`, but reading takes `map["a"]`.
- Fields can have defaults, `port: u16 = 80;`, and literals can leave those out.
- Where a struct is expected, its literal needs no type: `return { x, y };`,
  `connect({ port: 80 })`, `options: Options = {}`, `(x) => { x, y: 0 }`. Only `=> ({ x })` with a single short
  field needs parentheses.
- `if (a) { x } else { y }` gives a value, and so does `a ? x : y`. To leave early:
  `const n = text.parseU64() ?? return Err("no number");`.
- `counts.get(key) ?? 0` and `names.first() ?? "none"` work although `get` and `first` return
  references.
- `T | null` must be checked: `?? other`, `!`, or `if (x != null)`, after which
  a `const` can be used directly, and so can a field like `node.next` unless it is behind
  `&mut`. There is no `?.`, use `x.asRef().map((value) => ...)`.
- `name ??= value;` fills in what is null. `text += more;` appends to a `String`.
- An iterator in a `let` or behind `&mut` is used up by `take`, `map`, or a loop. Write
  `(&mut lines).take(2)` or `for (const line of &mut lines)` to go on with the rest later.
- `value is pattern` is a condition, also where other languages write `if (const x = y)`: `if (map.get(key) is Some(x) && *x > 2) { }`,
  `while (list.pop() is Some(item)) { }`, `if (!(shape is Circle(r))) { return; }` with
  `r` usable afterwards. `&value is ...` does not move the value.
- `Point { ...point, x: 1.0 }` takes the other fields from a value, which comes first.
- `let items = Vector.new();` gets its type from later lines such as `items.push(1)`.
  Fields, parameters, and results always need one.
- `Vector.of([a, b])` moves values into a vector, `Vector.from` copies them.
  `Map.from([(key, value)])` works the same way for pairs.
- Lists match by their elements: `match (args) { [] => ..., ["add", name] => ...,
  [first, ..rest] => ... }`. The names are references.
- Alternatives share names: `Square(side) | Cube(side) => side * side`.
- `match` must cover every case. A name of a constant compares with its value,
  other names are new variables. Its arms are expressions or blocks, guards
  need parentheses: `n if (n < 0) => ...`.
- A `move` closure can give away what it owns only where a `once () => T` is expected, as in
  `Thread.start(move () => handle(stream))` or `option.map(move (x) => (name, x))`. Fields
  and results need `move once () => T`. `move () => T` can be called many times.
- Values that own memory move when they are assigned or passed. Pass `&x` to
  read, `&mut x` to change, and `x.clone()` to copy. A method that changes
  its receiver needs a `let` variable.
- A name can have one `&mut` or many `&` at a time, until their last use. When
  the compiler reports a conflict, copy the needed value first or shorten the
  borrow.
- Structs that hold references work without any annotation. A function cannot
  return a reference to its own locals.
- Imports name files, `import { a } from "./other.dm";`, or modules of the
  library, `import { Json } from "std/json";`. `String`, `Vector`, `Map`,
  `print`, `println`, `assert`, and `panic` are always there.

## Where to find things

| Need | Module |
|---|---|
| files and directories, changes to them | `std/fs`, `std/path`, `std/watch` |
| standard input and output, lines of a file or connection | `std/io`: `for (const line of BufferedReader.new(File.open(path)?)) { ... }` with `line?` inside, `reader.readLine()?`, and the interfaces `Reader` and `Writer` |
| colors, single keys, passwords, size of the window | `std/terminal` |
| programs, arguments, environment | `std/process`, `std/args` |
| letters and digits of bytes | `std/ascii` |
| upper and lower case, letters, and graphemes of all languages | `std/unicode` |
| shared libraries opened at run time | `std/library` |
| files that become part of the program | `embedText("help.txt")`, `embedBytes`, and `embedDirectory` in `std/embed`, with paths next to the source file |
| JSON, TOML, CSV, XML | `std/json`, `std/toml`, `std/csv`, `std/xml`. `implements FromJson, ToJson` gives a type `const shop: Shop = parseJson(text)?` and `toJson()` |
| HTTP/1.1 and HTTP/2, WebSockets, encrypted connections, sockets | `std/http` (`Client`, `AsyncClient` for many requests at once, `download` and `Request.stream` for large bodies), `std/websocket`, `std/tls`, `std/net` |
| WebSockets on a server | `upgradeWebSocket(&request, (socket) => ...)` in `std/websocket` answers a request of `std/http`, `socket.sender()` sends from anywhere |
| routes, forms, uploads, cookies, static files | `std/web` |
| archives, compression | `std/zip`, `std/tar`, `std/compress` |
| regular expressions | `std/regex` |
| log lines | `std/log` |
| threads, locks, channels | `std/thread`, `std/sync` |
| `async` and `await` | `std/async`. `main` can be async, and tests can await. `const task = await spawn(work());` starts a task, `await task.join()` gives its result, `task.cancel()` stops it. `async { ... }` is a future, `async (x) => ...` a closure that can await, and `async move` owns what it uses, for `spawn` and `serve`. Share values with `Arc` or `Rc` there. `for await (const line of AsyncBufferedReader.new(stream))` reads lines, `stream.split()` gives a reader and a writer, `every(duration)` ticks, and `receiver.receiveAsync()` waits for a `channel` |
| time, random numbers, hashes | `std/time`, `std/random`, `std/hash` |
| windows for macOS, Windows, and Linux | the package `gui` (`doom add gui`): pages in HTML, CSS, and JavaScript, also with React or Vue, that call functions of the program. `doom install gui` gives you `gui new`, `gui dev`, and `gui build` for installers. `doom docs pkg/gui` has the details |
| graphics cards | `kernel` functions, see the guide, and `std/gpu` |
| time zones | `std/timezone` |
| encryption, signatures, passwords, identifiers | `std/crypto`, `std/uuid` |
| big integers | `std/bigint` |
| sets, queues, heaps, sorted maps | `std/set`, `std/bitset`, `std/deque`, `std/heap`, `std/sortedmap` |
| shared ownership | `std/box`; `Box`, `Rc`, `Arc`, and `Owned` need no `get()` for fields, methods, and `&T` arguments |
| text for any value, tests that show values | `std/debug` `std/testing` |
| measuring functions | `std/bench` |

`doom docs std/fs` shows every declaration of a module as it is installed.
